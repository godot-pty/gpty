//! One media session: a decode thread, bounded queues, and a polled status.
//!
//! The thread owns the FFmpeg input and decoder contexts for its whole life.
//! The caller owns the session handle and polls the queues; when a queue is
//! full the worker blocks in `send_timeout` (checking the stop flag), which is
//! backpressure, not loss. Closing drops the handle, sets the flag, and joins
//! the worker for at most [`CLOSE_TIMEOUT_MS`] before abandoning it.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, SyncSender, TryRecvError, TrySendError, sync_channel};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use ffmpeg_the_third as ffmpeg;

use crate::error::MediaError;
use crate::probe::{AudioStream, OpenedInput, VideoStream, frame_time_us, open_input};
use crate::{
    CLOSE_TIMEOUT_MS, MAX_AUDIO_FRAME_SAMPLES, MAX_CHANNELS, MAX_FRAME_BYTES, MAX_SAMPLE_RATE,
    MAX_VIDEO_DIMENSION, MIN_SAMPLE_RATE, OPEN_TIMEOUT_MS,
};

/// Frames buffered ahead of the UI. Two 4K frames is already the largest
/// allocation the session will make without the caller consuming.
const VIDEO_QUEUE_FRAMES: usize = 2;
/// Audio chunks buffered ahead of the UI (each chunk is ~2048 frames).
const AUDIO_QUEUE_CHUNKS: usize = 16;
/// Interleaved frames accumulated per audio chunk before it is queued.
const AUDIO_CHUNK_FRAMES: usize = 2048;
/// How often a worker blocked on a full queue re-checks `stop`.
const SEND_POLL: Duration = Duration::from_millis(5);
/// How often the close path re-checks whether the worker has left.
const JOIN_POLL: Duration = Duration::from_millis(10);
/// Longest a seek caller waits for room in the worker's command queue.
const COMMAND_TIMEOUT: Duration = Duration::from_millis(50);

#[derive(Debug, Clone)]
pub struct OpenConfig {
    pub path: String,
    /// Output sample rate. The caller passes the rate its audio sink uses.
    pub sample_rate: u32,
    pub channels: u16,
    /// Downscale to fit this box while preserving aspect. Zero means native.
    pub max_width: u32,
    pub max_height: u32,
    /// Decode video. A caller that is not consuming both streams must turn
    /// the other off: an unconsumed queue is backpressure, so a video-only
    /// caller would otherwise be stalled by audio it never polls.
    pub video: bool,
    /// Decode audio.
    pub audio: bool,
}

impl OpenConfig {
    pub fn new(path: impl Into<String>) -> Self {
        Self {
            path: path.into(),
            sample_rate: 48_000,
            channels: 2,
            max_width: 0,
            max_height: 0,
            video: true,
            audio: true,
        }
    }

    fn validate(&self) -> Result<(), MediaError> {
        if !(MIN_SAMPLE_RATE..=MAX_SAMPLE_RATE).contains(&self.sample_rate) {
            return Err(MediaError::too_large(format!(
                "sample rate {} is outside {}..={MAX_SAMPLE_RATE}",
                self.sample_rate, MIN_SAMPLE_RATE
            )));
        }
        if self.channels == 0 || self.channels > MAX_CHANNELS {
            return Err(MediaError::too_large(format!(
                "channel count {} is outside 1..={MAX_CHANNELS}",
                self.channels
            )));
        }
        if self.max_width > MAX_VIDEO_DIMENSION || self.max_height > MAX_VIDEO_DIMENSION {
            return Err(MediaError::too_large(format!(
                "requested frame box {}x{} exceeds {MAX_VIDEO_DIMENSION}",
                self.max_width, self.max_height
            )));
        }
        if !self.video && !self.audio {
            return Err(MediaError::unsupported_codec(
                "the session must request video or audio",
            ));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionState {
    Opening,
    Playing,
    Finished,
    Failed,
}

impl SessionState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Opening => "opening",
            Self::Playing => "playing",
            Self::Finished => "finished",
            Self::Failed => "failed",
        }
    }
}

#[derive(Debug, Clone)]
pub struct VideoFrame {
    pub width: u32,
    pub height: u32,
    pub pts_us: u64,
    pub keyframe: bool,
    /// Tightly packed RGBA8, `width * height * 4` bytes.
    pub data: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct AudioChunk {
    pub sample_rate: u32,
    pub channels: u16,
    pub pts_us: u64,
    /// Interleaved f32 samples.
    pub data: Vec<f32>,
}

impl AudioChunk {
    pub fn frames(&self) -> usize {
        if self.channels == 0 {
            0
        } else {
            self.data.len() / self.channels as usize
        }
    }
}

#[derive(Debug, Clone)]
pub struct SessionStatus {
    pub state: SessionState,
    pub position_us: u64,
    pub duration_us: Option<u64>,
    pub info: Option<crate::MediaInfo>,
    pub error: Option<MediaError>,
}

#[derive(Default)]
struct StatusInner {
    state: Option<SessionState>,
    position_us: u64,
    info: Option<crate::MediaInfo>,
    error: Option<MediaError>,
}

struct Shared {
    stop: Arc<AtomicBool>,
    /// Highest seek the caller has issued and successfully queued. A frame is
    /// presentable only once `epoch` has caught up with it, so nothing queued
    /// on the timeline being replaced reaches the pane while a seek is applied.
    pending: AtomicU64,
    /// Highest seek the worker has applied. Frames carry the epoch they were
    /// queued under; `poll_*` discards everything older.
    epoch: AtomicU64,
    inner: Mutex<StatusInner>,
}

impl Shared {
    fn new() -> Self {
        Self {
            stop: Arc::new(AtomicBool::new(false)),
            pending: AtomicU64::new(0),
            epoch: AtomicU64::new(0),
            inner: Mutex::new(StatusInner {
                state: Some(SessionState::Opening),
                ..StatusInner::default()
            }),
        }
    }

    fn set_ready(&self, info: crate::MediaInfo) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.state = Some(SessionState::Playing);
            guard.info = Some(info);
        }
    }

    fn set_position(&self, position_us: u64) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.position_us = guard.position_us.max(position_us);
        }
    }

    fn finish(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.state = Some(SessionState::Finished);
        }
    }

    /// Claim the next seek serial; the caller queues the command carrying it.
    fn begin_seek(&self) -> u64 {
        self.pending.fetch_add(1, Ordering::SeqCst) + 1
    }

    /// Undo [`Self::begin_seek`] for a seek the command queue refused.
    ///
    /// The compare-exchange fails when a later seek was issued in between,
    /// which is the right answer: that one still has to be applied.
    fn abandon_seek(&self, serial: u64) {
        let _ =
            self.pending
                .compare_exchange(serial, serial - 1, Ordering::SeqCst, Ordering::SeqCst);
    }

    /// True when every frame queued so far belongs to a seek the worker applied.
    fn settled(&self, epoch: u64) -> bool {
        self.pending.load(Ordering::SeqCst) == epoch
    }

    fn set_playing(&self) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.state = Some(SessionState::Playing);
            guard.error = None;
        }
    }

    fn fail(&self, error: MediaError) {
        if let Ok(mut guard) = self.inner.lock() {
            guard.state = Some(SessionState::Failed);
            guard.error = Some(error);
        }
    }

    fn status(&self) -> SessionStatus {
        let guard = match self.inner.lock() {
            Ok(guard) => guard,
            Err(_) => {
                return SessionStatus {
                    state: SessionState::Failed,
                    position_us: 0,
                    duration_us: None,
                    info: None,
                    error: Some(MediaError::io("media status lock poisoned")),
                };
            }
        };
        SessionStatus {
            state: guard.state.unwrap_or(SessionState::Opening),
            position_us: guard.position_us,
            duration_us: guard.info.as_ref().and_then(|info| info.duration_us),
            info: guard.info.clone(),
            error: guard.error.clone(),
        }
    }
}

enum Command {
    /// Target position and the seek serial the worker must publish as the
    /// applied epoch. There is no acknowledgement: the caller must not wait on
    /// a decoder that may be stuck inside a libavcodec call, and `poll_*`
    /// filters the replaced timeline instead.
    Seek {
        position_us: u64,
        serial: u64,
    },
    Stop,
}

enum Startup {
    Ready,
    Failed(MediaError),
}

struct QueuedVideo {
    epoch: u64,
    frame: VideoFrame,
}

struct QueuedAudio {
    epoch: u64,
    chunk: AudioChunk,
}

/// Per-stream position state across a seek. Video and audio keep separate
/// skip deadlines because the demuxer may land the two streams on different
/// keyframes.
#[derive(Default)]
struct VideoCursor {
    last_pts_us: u64,
    skip_until: Option<u64>,
}

#[derive(Default)]
struct AudioCursor {
    skip_until: Option<u64>,
}

/// A live media session. Dropping it stops the worker and joins it for at most
/// [`CLOSE_TIMEOUT_MS`]; a worker stuck inside a decode call is abandoned.
pub struct MediaSession {
    commands: SyncSender<Command>,
    video_rx: Receiver<QueuedVideo>,
    audio_rx: Receiver<QueuedAudio>,
    ready_rx: Option<Receiver<Startup>>,
    shared: Arc<Shared>,
    worker: Option<JoinHandle<()>>,
}

impl MediaSession {
    /// Open and wait for the stream information. This is the test-friendly
    /// form; the GUI uses [`Self::start`] so a crafted file cannot block the
    /// Godot thread for the open/probe budget.
    pub fn open(config: OpenConfig) -> Result<Self, MediaError> {
        let mut session = Self::start(config)?;
        session.wait_ready()?;
        Ok(session)
    }

    /// Start a session and return immediately. The worker reports `Opening`,
    /// then `Playing` with `info`, or `Failed` with an error in `status()`.
    /// The path and configuration are still validated synchronously.
    pub fn start(config: OpenConfig) -> Result<Self, MediaError> {
        config.validate()?;
        crate::validate_path(&config.path)?;
        let (command_tx, command_rx) = sync_channel(8);
        let (video_tx, video_rx) = sync_channel(VIDEO_QUEUE_FRAMES);
        let (audio_tx, audio_rx) = sync_channel(AUDIO_QUEUE_CHUNKS);
        let (ready_tx, ready_rx) = sync_channel(1);
        let shared = Arc::new(Shared::new());
        let worker_shared = shared.clone();
        // A panic in the worker (a bug in a C binding, never a file refusal)
        // must surface as a failed session: without this the thread dies
        // without sending `Startup` or touching the status, and the pane sits
        // on "Opening" forever while `drop` joins the dead thread.
        let panic_ready = ready_tx.clone();
        let panic_shared = shared.clone();
        let worker = thread::Builder::new()
            .name("gpty-media".to_string())
            .spawn(move || {
                let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    worker_main(
                        config,
                        command_rx,
                        video_tx,
                        audio_tx,
                        ready_tx,
                        worker_shared,
                    )
                }));
                if outcome.is_err() {
                    let error = MediaError::decode("decode worker panicked");
                    panic_shared.fail(error.clone());
                    let _ = panic_ready.send(Startup::Failed(error));
                }
                #[cfg(test)]
                stuck::record_exit();
            })
            .map_err(|e| MediaError::io(format!("cannot start media worker: {e}")))?;

        Ok(Self {
            commands: command_tx,
            video_rx,
            audio_rx,
            ready_rx: Some(ready_rx),
            shared,
            worker: Some(worker),
        })
    }

    fn wait_ready(&mut self) -> Result<(), MediaError> {
        let Some(ready_rx) = self.ready_rx.take() else {
            return Ok(());
        };
        match ready_rx.recv_timeout(Duration::from_millis(OPEN_TIMEOUT_MS + 1_000)) {
            Ok(Startup::Ready) => Ok(()),
            Ok(Startup::Failed(error)) => {
                self.stop_and_join();
                Err(error)
            }
            Err(_) => {
                self.stop_and_join();
                Err(MediaError::open("timed out opening media"))
            }
        }
    }

    pub fn status(&self) -> SessionStatus {
        self.shared.status()
    }

    /// Ask the worker to seek to `position_us`, without waiting for it.
    ///
    /// The command carries a serial the worker publishes as the applied epoch;
    /// until it does, `poll_video`/`poll_audio` deliver nothing, so the pane
    /// never shows a frame from the timeline being replaced. Waiting here
    /// instead held the Godot thread for as long as a stuck decoder kept the
    /// worker away from its command queue - the old contract's 5 s deadline,
    /// once per slider step. A seek the worker cannot apply fails the session,
    /// which `status()` reports.
    pub fn seek(&self, position_us: u64) -> Result<(), MediaError> {
        if self.shared.stop.load(Ordering::Relaxed) {
            return Err(MediaError::closed());
        }
        let serial = self.shared.begin_seek();
        let deadline = std::time::Instant::now() + COMMAND_TIMEOUT;
        loop {
            match self.commands.try_send(Command::Seek {
                position_us,
                serial,
            }) {
                Ok(()) => return Ok(()),
                Err(TrySendError::Full(_)) => {
                    if std::time::Instant::now() >= deadline {
                        self.shared.abandon_seek(serial);
                        return Err(MediaError::seek("decode worker is busy"));
                    }
                    thread::sleep(Duration::from_millis(5));
                }
                Err(TrySendError::Disconnected(_)) => {
                    self.shared.abandon_seek(serial);
                    return Err(MediaError::closed());
                }
            }
        }
    }

    /// Drain up to `max_frames` decoded frames. Never blocks.
    ///
    /// While a seek is in flight (`pending` ahead of `epoch`) every queued
    /// frame belongs to the timeline being replaced: the loop consumes and
    /// drops them instead of returning them. It must keep consuming - the
    /// worker blocks on a full queue and only reaches its command check once
    /// there is room, so returning early here would deadlock the seek against
    /// a decoder that is merely busy.
    pub fn poll_video(&self, max_frames: usize) -> Vec<VideoFrame> {
        let epoch = self.shared.epoch.load(Ordering::Relaxed);
        let settled = self.shared.settled(epoch);
        let mut frames = Vec::new();
        for _ in 0..max_frames {
            match self.video_rx.try_recv() {
                Ok(queued) if settled && queued.epoch == epoch => frames.push(queued.frame),
                Ok(_) => continue,
                Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
            }
        }
        frames
    }

    /// Drain up to `max_chunks` decoded audio chunks. Never blocks.
    ///
    /// Same gate as [`Self::poll_video`]: pre-seek chunks are dropped, not
    /// delivered, and the queue is still drained so the worker can reach its
    /// command check.
    pub fn poll_audio(&self, max_chunks: usize) -> Vec<AudioChunk> {
        let epoch = self.shared.epoch.load(Ordering::Relaxed);
        let settled = self.shared.settled(epoch);
        let mut chunks = Vec::new();
        for _ in 0..max_chunks {
            match self.audio_rx.try_recv() {
                Ok(queued) if settled && queued.epoch == epoch => chunks.push(queued.chunk),
                Ok(_) => continue,
                Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
            }
        }
        chunks
    }

    fn stop_and_join(&mut self) {
        self.shared.stop.store(true, Ordering::Relaxed);
        // Wakes the worker out of the finished-state wait, or out of a full
        // queue, so a healthy one leaves immediately.
        let _ = self.commands.try_send(Command::Stop);
        self.join_worker();
    }

    /// Join the worker, but never for longer than [`CLOSE_TIMEOUT_MS`].
    ///
    /// A worker inside a libavcodec call - the demuxer's read, or a decoder a
    /// crafted bitstream makes spin - cannot see `stop`, and joining it would
    /// hold the Godot thread forever: the pane close, and the window quit that
    /// drops every session. Past the budget the handle is dropped, which
    /// detaches the thread. Its FFmpeg contexts stay allocated and are freed by
    /// the thread itself when the call returns; nothing may free them under a
    /// running decoder.
    fn join_worker(&mut self) {
        let Some(worker) = self.worker.take() else {
            return;
        };
        let deadline = Instant::now() + Duration::from_millis(CLOSE_TIMEOUT_MS);
        while !worker.is_finished() {
            if Instant::now() >= deadline {
                log::warn!(
                    "media decode worker did not stop within {CLOSE_TIMEOUT_MS} ms; \
                     abandoning its thread"
                );
                return;
            }
            thread::sleep(JOIN_POLL);
        }
        let _ = worker.join();
    }
}

impl Drop for MediaSession {
    fn drop(&mut self) {
        self.stop_and_join();
    }
}

/// A decoder call that never returns, for the close bound's test.
///
/// `Packet::read`, `send_packet` and `receive_frame` are calls into C: a
/// crafted file can keep the worker inside one of them without it ever
/// consulting `stop`, and no fixture produces that on demand. The seam parks
/// the worker at the same point instead - the first call the loop would make
/// into libavcodec - until the test releases it. It is `cfg(test)` only, so
/// the shipped worker has no branch to take, and the test that arms it lives
/// in this file because an integration test cannot see the item.
#[cfg(test)]
mod stuck {
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc::{Receiver, SyncSender, sync_channel};

    struct Seam {
        /// Worker to test: the worker has reached the parked call.
        parked: SyncSender<()>,
        /// Test to worker: the parked call may return.
        release: Receiver<()>,
    }

    static SEAM: Mutex<Option<Seam>> = Mutex::new(None);
    /// Serialises the tests that arm the seam: it is one global slot and
    /// `cargo test` runs them on parallel threads.
    static LOCK: Mutex<()> = Mutex::new(());
    /// Workers that returned, so a test can tell that a detached thread still
    /// finishes by itself once the stuck call comes back.
    static EXITED: AtomicUsize = AtomicUsize::new(0);

    /// Take the seam for the duration of one test.
    pub(super) fn lock() -> std::sync::MutexGuard<'static, ()> {
        LOCK.lock().unwrap_or_else(|poison| poison.into_inner())
    }

    /// Arm the seam for the next worker. Returns the two ends the test keeps.
    pub(super) fn arm() -> (Receiver<()>, SyncSender<()>) {
        let (parked_tx, parked_rx) = sync_channel(1);
        let (release_tx, release_rx) = sync_channel(1);
        *SEAM.lock().expect("stuck seam lock") = Some(Seam {
            parked: parked_tx,
            release: release_rx,
        });
        (parked_rx, release_tx)
    }

    /// The worker side: park once, where a libavcodec call would run.
    pub(super) fn park() {
        let seam = SEAM.lock().expect("stuck seam lock").take();
        if let Some(seam) = seam {
            let _ = seam.parked.send(());
            let _ = seam.release.recv();
        }
    }

    pub(super) fn record_exit() {
        EXITED.fetch_add(1, Ordering::SeqCst);
    }

    pub(super) fn exits() -> usize {
        EXITED.load(Ordering::SeqCst)
    }
}

fn worker_main(
    config: OpenConfig,
    commands: Receiver<Command>,
    video_tx: SyncSender<QueuedVideo>,
    audio_tx: SyncSender<QueuedAudio>,
    ready_tx: SyncSender<Startup>,
    shared: Arc<Shared>,
) {
    let opened = match open_input(
        &config.path,
        shared.stop.clone(),
        config.video,
        config.audio,
    ) {
        Ok(opened) => opened,
        Err(error) => {
            shared.fail(error.clone());
            let _ = ready_tx.send(Startup::Failed(error));
            return;
        }
    };
    let OpenedInput {
        mut input,
        info,
        mut video,
        mut audio,
    } = opened;
    shared.set_ready(info.clone());
    if ready_tx.send(Startup::Ready).is_err() {
        return;
    }
    // Stands in for the first call into libavcodec below (tests only).
    #[cfg(test)]
    stuck::park();

    let mut video_pipeline = VideoPipeline::new(config.max_width, config.max_height);
    let mut audio_pipeline = AudioPipeline::new(config.sample_rate, config.channels);
    // Frames decoded after a seek may start at the keyframe *before* the
    // target; the cursors drop them until the first frame at or past it.
    let mut video_cursor = VideoCursor::default();
    let mut audio_cursor = AudioCursor::default();

    'session: loop {
        'decode: loop {
            if shared.stop.load(Ordering::Relaxed) {
                return;
            }
            while let Ok(command) = commands.try_recv() {
                match command {
                    Command::Stop => return,
                    Command::Seek {
                        position_us,
                        serial,
                    } => {
                        if let Err(error) = seek(
                            &mut input,
                            position_us,
                            video.as_mut(),
                            audio.as_mut(),
                            &mut audio_pipeline,
                        ) {
                            shared.fail(error);
                            break 'decode;
                        }
                        shared.epoch.store(serial, Ordering::Relaxed);
                        shared.set_position(position_us);
                        video_cursor.last_pts_us = position_us;
                        video_cursor.skip_until = Some(position_us);
                        audio_cursor.skip_until = Some(position_us);
                        // Published before the loop resumes, so `poll_*` starts
                        // delivering this timeline's frames and the skip rule
                        // admits the next one.
                    }
                }
            }

            // A fresh packet each read: `av_read_frame` requires an empty packet,
            // and the previous packet may still be referenced by the decoder.
            let mut packet = ffmpeg::codec::packet::Packet::empty();
            match packet.read(&mut input) {
                Ok(()) => {
                    let stream_index = packet.stream();
                    if let Some(stream) = video.as_mut()
                        && stream_index == stream.index
                        && let Err(error) = decode_video_packet(
                            stream,
                            &packet,
                            &mut video_pipeline,
                            &video_tx,
                            &shared,
                            &mut video_cursor,
                        )
                    {
                        shared.fail(error);
                        return;
                    }
                    if let Some(stream) = audio.as_mut()
                        && stream_index == stream.index
                        && let Err(error) = decode_audio_packet(
                            stream,
                            &packet,
                            &mut audio_pipeline,
                            &audio_tx,
                            &shared,
                            &mut audio_cursor,
                        )
                    {
                        shared.fail(error);
                        return;
                    }
                }
                Err(ffmpeg::Error::Eof) => {
                    let mut error = None;
                    if let Some(stream) = video.as_mut() {
                        let _ = stream.decoder.send_eof();
                        if let Err(e) = drain_video(
                            stream,
                            &mut video_pipeline,
                            &video_tx,
                            &shared,
                            &mut video_cursor,
                            None,
                            false,
                        ) {
                            error = Some(e);
                        }
                    }
                    if let Some(stream) = audio.as_mut() {
                        let _ = stream.decoder.send_eof();
                        if let Err(e) = drain_audio(
                            stream,
                            &mut audio_pipeline,
                            &audio_tx,
                            &shared,
                            &mut audio_cursor,
                        ) {
                            error = Some(e);
                        }
                    }
                    if error.is_none()
                        && let Err(e) = audio_pipeline.flush(&audio_tx, &shared)
                    {
                        error = Some(e);
                    }
                    match error {
                        Some(error) => {
                            shared.fail(error);
                            return;
                        }
                        None => {
                            shared.finish();
                            break 'decode;
                        }
                    }
                }
                Err(error) => {
                    shared.fail(MediaError::decode(format!("read failed: {error}")));
                    return;
                }
            }
        }

        // Finished: stay alive so a seek/replay from the transport controls
        // can restart decoding. Without this, a seek after the last frame
        // would race the worker's exit and answer `closed`.
        loop {
            if shared.stop.load(Ordering::Relaxed) {
                return;
            }
            match commands.recv_timeout(Duration::from_millis(100)) {
                Ok(Command::Stop) => return,
                Ok(Command::Seek {
                    position_us,
                    serial,
                }) => {
                    match seek(
                        &mut input,
                        position_us,
                        video.as_mut(),
                        audio.as_mut(),
                        &mut audio_pipeline,
                    ) {
                        Ok(()) => {
                            shared.set_playing();
                            shared.epoch.store(serial, Ordering::Relaxed);
                            shared.set_position(position_us);
                            video_cursor.last_pts_us = position_us;
                            video_cursor.skip_until = Some(position_us);
                            audio_cursor.skip_until = Some(position_us);
                            continue 'session;
                        }
                        Err(error) => {
                            shared.fail(error);
                            return;
                        }
                    }
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => return,
            }
        }
    }
}

fn seek(
    input: &mut ffmpeg::format::context::Input,
    position_us: u64,
    video: Option<&mut VideoStream>,
    audio: Option<&mut AudioStream>,
    audio_pipeline: &mut AudioPipeline,
) -> Result<(), MediaError> {
    let ts = position_us.min(i64::MAX as u64) as i64;
    input
        .seek(ts, ..=ts)
        .map_err(|e| MediaError::seek(format!("seek to {position_us} µs failed: {e}")))?;
    if let Some(stream) = video {
        stream.decoder.flush();
    }
    if let Some(stream) = audio {
        stream.decoder.flush();
    }
    audio_pipeline.reset();
    Ok(())
}

fn decode_video_packet(
    stream: &mut VideoStream,
    packet: &ffmpeg::codec::packet::Packet,
    pipeline: &mut VideoPipeline,
    tx: &SyncSender<QueuedVideo>,
    shared: &Shared,
    cursor: &mut VideoCursor,
) -> Result<(), MediaError> {
    let packet_pts = packet.pts().map(|pts| frame_time_us(pts, stream.time_base));
    let keyframe = packet.is_key();
    match stream.decoder.send_packet(packet) {
        Ok(()) => {}
        Err(error) if is_again(&error) => {
            drain_video(stream, pipeline, tx, shared, cursor, packet_pts, keyframe)?;
            stream
                .decoder
                .send_packet(packet)
                .map_err(|e| MediaError::decode(format!("send packet failed: {e}")))?;
        }
        Err(error) => {
            return Err(MediaError::decode(format!("send packet failed: {error}")));
        }
    }
    drain_video(stream, pipeline, tx, shared, cursor, packet_pts, keyframe)
}

fn drain_video(
    stream: &mut VideoStream,
    pipeline: &mut VideoPipeline,
    tx: &SyncSender<QueuedVideo>,
    shared: &Shared,
    cursor: &mut VideoCursor,
    packet_pts_us: Option<u64>,
    keyframe: bool,
) -> Result<(), MediaError> {
    let mut frame = ffmpeg::frame::Video::empty();
    loop {
        match stream.decoder.receive_frame(&mut frame) {
            Ok(()) => {
                let pts_us = frame
                    .pts()
                    .map(|pts| frame_time_us(pts, stream.time_base))
                    .or(packet_pts_us)
                    .unwrap_or(cursor.last_pts_us);
                cursor.last_pts_us = pts_us;
                if let Some(target) = cursor.skip_until {
                    if pts_us < target {
                        continue;
                    }
                    cursor.skip_until = None;
                }
                let (width, height, data) = pipeline.convert(&frame)?;
                let out = QueuedVideo {
                    epoch: shared.epoch.load(Ordering::Relaxed),
                    frame: VideoFrame {
                        width,
                        height,
                        pts_us,
                        keyframe,
                        data,
                    },
                };
                if !send_bounded(tx, out, shared) {
                    return Err(MediaError::closed());
                }
                shared.set_position(pts_us);
            }
            Err(error) if is_again(&error) => break,
            Err(ffmpeg::Error::Eof) => break,
            Err(error) => {
                return Err(MediaError::decode(format!("video decode failed: {error}")));
            }
        }
    }
    Ok(())
}

fn decode_audio_packet(
    stream: &mut AudioStream,
    packet: &ffmpeg::codec::packet::Packet,
    pipeline: &mut AudioPipeline,
    tx: &SyncSender<QueuedAudio>,
    shared: &Shared,
    cursor: &mut AudioCursor,
) -> Result<(), MediaError> {
    match stream.decoder.send_packet(packet) {
        Ok(()) => {}
        Err(error) if is_again(&error) => {
            drain_audio(stream, pipeline, tx, shared, cursor)?;
            stream
                .decoder
                .send_packet(packet)
                .map_err(|e| MediaError::decode(format!("send packet failed: {e}")))?;
        }
        Err(error) => {
            return Err(MediaError::decode(format!("send packet failed: {error}")));
        }
    }
    drain_audio(stream, pipeline, tx, shared, cursor)
}

fn drain_audio(
    stream: &mut AudioStream,
    pipeline: &mut AudioPipeline,
    tx: &SyncSender<QueuedAudio>,
    shared: &Shared,
    cursor: &mut AudioCursor,
) -> Result<(), MediaError> {
    let mut frame = ffmpeg::frame::Audio::empty();
    loop {
        match stream.decoder.receive_frame(&mut frame) {
            Ok(()) => {
                if let Some(target) = cursor.skip_until {
                    let pts_us = frame
                        .pts()
                        .map(|pts| frame_time_us(pts, stream.time_base))
                        .unwrap_or(target);
                    let duration_us =
                        frame.samples() as u64 * 1_000_000 / frame.rate().max(1) as u64;
                    if pts_us.saturating_add(duration_us) < target {
                        continue;
                    }
                    cursor.skip_until = None;
                }
                let chunks = pipeline.push_frame(&mut frame, stream.time_base)?;
                for chunk in chunks {
                    let queued = QueuedAudio {
                        epoch: shared.epoch.load(Ordering::Relaxed),
                        chunk,
                    };
                    if !send_bounded(tx, queued, shared) {
                        return Err(MediaError::closed());
                    }
                }
            }
            Err(error) if is_again(&error) => break,
            Err(ffmpeg::Error::Eof) => break,
            Err(error) => {
                return Err(MediaError::decode(format!("audio decode failed: {error}")));
            }
        }
    }
    Ok(())
}

fn send_bounded<T>(tx: &SyncSender<T>, value: T, shared: &Shared) -> bool {
    let mut value = value;
    loop {
        match tx.try_send(value) {
            Ok(()) => return true,
            // The consumer has not caught up: wait, but keep checking the
            // stop flag so a close never waits on a pane that stopped polling.
            Err(TrySendError::Full(returned)) => {
                value = returned;
                if shared.stop.load(Ordering::Relaxed) {
                    return false;
                }
                thread::sleep(SEND_POLL);
            }
            Err(TrySendError::Disconnected(_)) => return false,
        }
    }
}

fn is_again(error: &ffmpeg::Error) -> bool {
    matches!(error, ffmpeg::Error::Other { errno } if *errno == libc::EAGAIN)
}

struct VideoPipeline {
    max_width: u32,
    max_height: u32,
    scaler: Option<ffmpeg::software::scaling::Context>,
    source: Option<(ffmpeg::format::Pixel, u32, u32)>,
    output: Option<(u32, u32)>,
}

impl VideoPipeline {
    fn new(max_width: u32, max_height: u32) -> Self {
        Self {
            max_width,
            max_height,
            scaler: None,
            source: None,
            output: None,
        }
    }

    fn convert(&mut self, frame: &ffmpeg::frame::Video) -> Result<(u32, u32, Vec<u8>), MediaError> {
        let width = frame.width();
        let height = frame.height();
        if width == 0 || height == 0 {
            return Err(MediaError::decode("decoded a zero-sized frame"));
        }
        // The probe refuses a stream that *declares* more than the cap, and
        // this refuses a frame that decodes beyond it: a container whose
        // parameters understate the picture would otherwise reach the scaler
        // with an 8K frame and only the byte cap standing in the way.
        if width > MAX_VIDEO_DIMENSION || height > MAX_VIDEO_DIMENSION {
            return Err(MediaError::too_large(format!(
                "decoded frame {width}x{height} exceeds the {MAX_VIDEO_DIMENSION} per-side cap"
            )));
        }
        let (out_w, out_h) = fit_frame(width, height, self.max_width, self.max_height);
        let bytes = (out_w as usize)
            .checked_mul(out_h as usize)
            .and_then(|pixels| pixels.checked_mul(4))
            .ok_or_else(|| MediaError::too_large("frame size overflow"))?;
        if bytes > MAX_FRAME_BYTES {
            return Err(MediaError::too_large(format!(
                "decoded frame {out_w}x{out_h} exceeds the frame cap"
            )));
        }

        let source = (frame.format(), width, height);
        if self.source != Some(source) || self.output != Some((out_w, out_h)) {
            self.scaler = Some(
                ffmpeg::software::scaling::Context::get(
                    frame.format(),
                    width,
                    height,
                    ffmpeg::format::Pixel::RGBA,
                    out_w,
                    out_h,
                    ffmpeg::software::scaling::Flags::BILINEAR,
                )
                .map_err(|e| MediaError::decode(format!("cannot create scaler: {e}")))?,
            );
            self.source = Some(source);
            self.output = Some((out_w, out_h));
        }

        let scaler = self
            .scaler
            .as_mut()
            .ok_or_else(|| MediaError::decode("scaler missing"))?;
        let mut output = ffmpeg::frame::Video::new(ffmpeg::format::Pixel::RGBA, out_w, out_h);
        scaler
            .run(frame, &mut output)
            .map_err(|e| MediaError::decode(format!("scale failed: {e}")))?;

        let stride = output.stride(0);
        let row = out_w as usize * 4;
        let data = output.data(0);
        let mut packed = Vec::with_capacity(bytes);
        for y in 0..out_h as usize {
            let start = y * stride;
            let end = start
                .checked_add(row)
                .ok_or_else(|| MediaError::too_large("row overflow"))?;
            if end > data.len() {
                return Err(MediaError::decode(
                    "scaled frame is shorter than its stride",
                ));
            }
            packed.extend_from_slice(&data[start..end]);
        }
        Ok((out_w, out_h, packed))
    }
}

fn fit_frame(width: u32, height: u32, max_width: u32, max_height: u32) -> (u32, u32) {
    if max_width == 0 || max_height == 0 {
        return (width, height);
    }
    if width <= max_width && height <= max_height {
        return (width, height);
    }
    let scale = (max_width as f64 / width as f64).min(max_height as f64 / height as f64);
    (
        ((width as f64 * scale).round() as u32).max(1),
        ((height as f64 * scale).round() as u32).max(1),
    )
}

struct AudioPipeline {
    target_rate: u32,
    target_channels: u16,
    target_layout: ffmpeg::ChannelLayout<'static>,
    target_mask: ffmpeg::ChannelLayoutMask,
    resampler: Option<ffmpeg::software::resampling::Context>,
    source: Option<(ffmpeg::format::Sample, u32, u32)>,
    acc: Vec<f32>,
    acc_pts_us: u64,
    acc_pts_rem: u64,
    next_pts_us: u64,
    next_pts_rem: u64,
}

impl AudioPipeline {
    fn new(target_rate: u32, target_channels: u16) -> Self {
        let layout = ffmpeg::ChannelLayout::default_for_channels(target_channels as u32);
        let mask = layout.mask().unwrap_or(ffmpeg::ChannelLayoutMask::STEREO);
        Self {
            target_rate,
            target_channels,
            target_layout: layout,
            target_mask: mask,
            resampler: None,
            source: None,
            acc: Vec::new(),
            acc_pts_us: 0,
            acc_pts_rem: 0,
            next_pts_us: 0,
            next_pts_rem: 0,
        }
    }

    /// A seek discards buffered samples and the resampler's delay.
    fn reset(&mut self) {
        self.acc.clear();
        self.resampler = None;
        self.source = None;
        self.acc_pts_us = 0;
        self.acc_pts_rem = 0;
        self.next_pts_us = 0;
        self.next_pts_rem = 0;
    }

    fn push_frame(
        &mut self,
        frame: &mut ffmpeg::frame::Audio,
        time_base: ffmpeg::Rational,
    ) -> Result<Vec<AudioChunk>, MediaError> {
        let source_rate = frame.rate();
        if source_rate == 0 {
            return Err(MediaError::decode("audio frame has no sample rate"));
        }
        if let Some(pts) = frame.pts() {
            self.next_pts_us = frame_time_us(pts, time_base);
            self.next_pts_rem = 0;
        }

        let decoded_channels = frame.ch_layout().channels();
        if decoded_channels > MAX_CHANNELS as u32 {
            return Err(MediaError::too_large(format!(
                "decoded audio frame has {decoded_channels} channels; the cap is {MAX_CHANNELS}"
            )));
        }
        let source_channels = decoded_channels.max(1);
        // PCM files may carry an unspecified channel layout (no mask);
        // `swresample` needs a mask, and it also compares the *frame's* layout
        // with the configured input. Normalize the frame itself, not just the
        // resampler, or conversion answers `InputChanged`.
        if frame.ch_layout().mask().is_none() {
            frame.set_ch_layout(ffmpeg::ChannelLayout::default_for_channels(source_channels));
        }
        let source_layout = frame.ch_layout().clone();
        let source = (frame.format(), source_rate, source_channels);
        if self.source != Some(source) {
            self.resampler = Some(
                ffmpeg::software::resampling::Context::get2(
                    frame.format(),
                    source_layout,
                    source_rate,
                    ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
                    self.target_layout.clone(),
                    self.target_rate,
                )
                .map_err(|e| MediaError::decode(format!("cannot create resampler: {e}")))?,
            );
            self.source = Some(source);
        }

        let resampler = self
            .resampler
            .as_mut()
            .ok_or_else(|| MediaError::decode("resampler missing"))?;
        // The output size is the source's samples scaled by the rate ratio, so
        // a file that claims a tiny rate turns a small packet into a huge
        // allocation. Check the arithmetic before `frame::Audio::new` allocates
        // anything, and refuse rather than truncate: a truncated frame would
        // desynchronise audio from the clock.
        let requested_samples =
            (frame.samples() as u64).saturating_mul(self.target_rate as u64) / source_rate as u64;
        if requested_samples > MAX_AUDIO_FRAME_SAMPLES {
            return Err(MediaError::too_large(format!(
                "resampling a {}-sample {source_rate} Hz frame to {} Hz needs \
                 {requested_samples} samples per channel; the cap is {MAX_AUDIO_FRAME_SAMPLES}",
                frame.samples(),
                self.target_rate
            )));
        }
        let capacity = requested_samples as usize + 512;
        let mut output = ffmpeg::frame::Audio::new(
            ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
            capacity,
            self.target_mask,
        );
        resampler
            .run(frame, &mut output)
            .map_err(|e| MediaError::decode(format!("resample failed: {e}")))?;

        let samples = output.samples();
        let channels = self.target_channels as usize;
        let needed = samples
            .checked_mul(channels)
            .and_then(|v| v.checked_mul(4))
            .ok_or_else(|| MediaError::too_large("audio buffer overflow"))?;
        let data = output.data(0);
        let usable = needed.min(data.len());
        let complete = usable - (usable % (channels * 4));
        if self.acc.is_empty() {
            self.acc_pts_us = self.next_pts_us;
            self.acc_pts_rem = self.next_pts_rem;
        }
        self.acc.extend(
            data[..complete]
                .as_chunks::<4>()
                .0
                .iter()
                .map(|b| f32::from_ne_bytes(*b)),
        );
        advance_audio_pts(
            &mut self.next_pts_us,
            &mut self.next_pts_rem,
            samples as u64,
            self.target_rate,
        );
        Ok(self.take_full_chunks())
    }

    fn take_full_chunks(&mut self) -> Vec<AudioChunk> {
        let channels = self.target_channels as usize;
        let chunk_samples = AUDIO_CHUNK_FRAMES * channels;
        let mut chunks = Vec::new();
        while self.acc.len() >= chunk_samples {
            let rest = self.acc.split_off(chunk_samples);
            let data = std::mem::replace(&mut self.acc, rest);
            chunks.push(AudioChunk {
                sample_rate: self.target_rate,
                channels: self.target_channels,
                pts_us: self.acc_pts_us,
                data,
            });
            advance_audio_pts(
                &mut self.acc_pts_us,
                &mut self.acc_pts_rem,
                AUDIO_CHUNK_FRAMES as u64,
                self.target_rate,
            );
        }
        chunks
    }

    fn flush(&mut self, tx: &SyncSender<QueuedAudio>, shared: &Shared) -> Result<(), MediaError> {
        if let Some(mut resampler) = self.resampler.take() {
            // Drain FFmpeg's resampler delay before emitting the tail.
            loop {
                let mut output = ffmpeg::frame::Audio::new(
                    ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
                    AUDIO_CHUNK_FRAMES,
                    self.target_mask,
                );
                match resampler.flush(&mut output) {
                    Ok(Some(_)) => {
                        self.append_output(&output);
                    }
                    Ok(None) => break,
                    Err(error) => {
                        return Err(MediaError::decode(format!(
                            "resample flush failed: {error}"
                        )));
                    }
                }
            }
            self.resampler = Some(resampler);
        }
        for chunk in self.take_full_chunks() {
            let queued = QueuedAudio {
                epoch: shared.epoch.load(Ordering::Relaxed),
                chunk,
            };
            if !send_bounded(tx, queued, shared) {
                return Err(MediaError::closed());
            }
        }
        if !self.acc.is_empty() {
            let data = std::mem::take(&mut self.acc);
            let chunk = AudioChunk {
                sample_rate: self.target_rate,
                channels: self.target_channels,
                pts_us: self.acc_pts_us,
                data,
            };
            let queued = QueuedAudio {
                epoch: shared.epoch.load(Ordering::Relaxed),
                chunk,
            };
            if !send_bounded(tx, queued, shared) {
                return Err(MediaError::closed());
            }
        }
        Ok(())
    }

    fn append_output(&mut self, output: &ffmpeg::frame::Audio) {
        let channels = self.target_channels as usize;
        let samples = output.samples();
        let needed = samples.saturating_mul(channels).saturating_mul(4);
        let data = output.data(0);
        let usable = needed.min(data.len());
        let complete = usable - (usable % (channels * 4));
        self.acc.extend(
            data[..complete]
                .as_chunks::<4>()
                .0
                .iter()
                .map(|b| f32::from_ne_bytes(*b)),
        );
    }
}

/// Advances a pts accumulator by `samples` target-rate samples, carrying the
/// fractional microsecond so per-step truncation cannot accumulate into drift.
fn advance_audio_pts(pts_us: &mut u64, rem: &mut u64, samples: u64, rate: u32) {
    let rate = rate as u64;
    let total = *rem + samples * 1_000_000;
    *pts_us += total / rate;
    *rem = total % rate;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stereo_mask() -> ffmpeg::ChannelLayoutMask {
        ffmpeg::ChannelLayout::default_for_channels(2)
            .mask()
            .expect("a defined stereo mask")
    }

    /// The amplification defect the audit's follow-up found: a tiny file can
    /// claim a tiny sample rate, and the resampler's output is `samples ×
    /// target_rate / source_rate`. A 4096-sample frame at 1 Hz would ask for
    /// 196 million samples per channel (≈780 MB) before any byte cap sees it.
    #[test]
    fn a_low_rate_frame_is_refused_before_the_allocation() {
        let mut pipeline = AudioPipeline::new(48_000, 2);
        let mut frame = ffmpeg::frame::Audio::new(
            ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
            4096,
            stereo_mask(),
        );
        frame.set_rate(1);
        let error = pipeline
            .push_frame(&mut frame, ffmpeg::Rational(1, 1))
            .expect_err("a 1 Hz frame must be refused instead of amplified");
        assert_eq!(error.code(), crate::MediaErrorCode::TooLarge);
    }

    /// A rate that merely stretches a normal frame is still fine: the cap is
    /// on the allocation, not on low-rate audio as such.
    #[test]
    fn an_eight_kilohertz_frame_still_resamples() {
        let mut pipeline = AudioPipeline::new(48_000, 2);
        let mut frame = ffmpeg::frame::Audio::new(
            ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
            1024,
            stereo_mask(),
        );
        frame.set_rate(8_000);
        let chunks = pipeline
            .push_frame(&mut frame, ffmpeg::Rational(1, 1000))
            .expect("8 kHz is within the cap");
        assert!(!chunks.is_empty(), "the frame must produce audio");
    }

    /// MEDIA-18: the resampler emits target-rate samples, so the pts-less
    /// accumulator must advance at the target rate. Advancing by the source
    /// rate made a 44.1 kHz file played at 48 kHz drift ~8.8% fast per frame.
    #[test]
    fn audio_pts_advance_at_the_target_rate() {
        let mut pipeline = AudioPipeline::new(48_000, 2);
        let channels = 2usize;
        let mut frame = ffmpeg::frame::Audio::new(
            ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
            1024,
            stereo_mask(),
        );
        frame.set_rate(44_100);
        assert!(frame.pts().is_none(), "the fixture pushes pts-less frames");

        let mut delivered_samples = 0usize;
        for _ in 0..8 {
            let chunks = pipeline
                .push_frame(&mut frame, ffmpeg::Rational(1, 44_100))
                .expect("a 44.1 kHz frame resamples to 48 kHz");
            for chunk in chunks {
                assert_eq!(chunk.sample_rate, 48_000);
                assert_eq!(chunk.data.len() % channels, 0);
                assert_eq!(
                    chunk.pts_us,
                    delivered_samples as u64 * 1_000_000 / 48_000,
                    "a chunk starting at target sample {delivered_samples} carries the wrong pts"
                );
                delivered_samples += chunk.data.len() / channels;
            }
            let total_samples = delivered_samples + pipeline.acc.len() / channels;
            let expected_next_pts_us = total_samples as u64 * 1_000_000 / 48_000;
            assert_eq!(
                pipeline.next_pts_us, expected_next_pts_us,
                "after {total_samples} target-domain samples the pts-less accumulator \
                 advanced {} us instead of {expected_next_pts_us} us",
                pipeline.next_pts_us
            );
        }
        assert!(
            delivered_samples >= AUDIO_CHUNK_FRAMES * 2,
            "expected multiple chunks"
        );
    }

    /// The probe refuses a stream that *declares* too large a picture; this is
    /// the decode-side check for a frame that arrives bigger than declared.
    #[test]
    fn a_decoded_frame_beyond_the_side_cap_is_refused() {
        let mut pipeline = VideoPipeline::new(0, 0);
        let frame = ffmpeg::frame::Video::new(ffmpeg::format::Pixel::YUV420P, 5000, 2);
        let error = pipeline
            .convert(&frame)
            .expect_err("a 5000 px side exceeds the cap");
        assert_eq!(error.code(), crate::MediaErrorCode::TooLarge);
    }

    /// Channel count is checked on the decoded frame, not only on the stream
    /// parameters (which a container can understate).
    #[test]
    fn a_decoded_frame_beyond_the_channel_cap_is_refused() {
        let mut pipeline = AudioPipeline::new(48_000, 2);
        let sixteen = ffmpeg::ChannelLayout::default_for_channels(16);
        let mut frame = ffmpeg::frame::Audio::new(
            ffmpeg::format::Sample::F32(ffmpeg::format::sample::Type::Packed),
            256,
            sixteen.mask().expect("a 16-channel mask"),
        );
        frame.set_rate(48_000);
        let error = pipeline
            .push_frame(&mut frame, ffmpeg::Rational(1, 48_000))
            .expect_err("16 channels exceeds the cap");
        assert_eq!(error.code(), crate::MediaErrorCode::TooLarge);
    }

    fn fixture(name: &str) -> String {
        std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures")
            .join(name)
            .to_string_lossy()
            .into_owned()
    }

    /// A decode call that never returns must not hold the close.
    ///
    /// The worker is parked where `receive_frame` would spin (a call that
    /// consults no interrupt callback, so `stop` is unreadable from inside it)
    /// and the session is dropped, which is exactly what a pane close and a
    /// window quit do. The drop has to return inside the close budget instead
    /// of joining the worker forever.
    #[test]
    fn a_stuck_decode_call_does_not_hold_the_close() {
        let _serial = stuck::lock();
        let (parked, release) = stuck::arm();
        let before = stuck::exits();
        let session =
            MediaSession::open(OpenConfig::new(fixture("wav.wav"))).expect("the wav fixture opens");
        parked
            .recv_timeout(Duration::from_secs(10))
            .expect("the worker never reached the decode call");

        let started = Instant::now();
        drop(session);
        let elapsed = started.elapsed();
        assert_eq!(
            stuck::exits(),
            before,
            "the parked worker cannot have returned yet"
        );
        assert!(
            elapsed < Duration::from_millis(CLOSE_TIMEOUT_MS + 1_500),
            "dropping a session stuck in a decode call took {elapsed:?}"
        );

        // Releasing the call lets the abandoned thread see `stop` and free its
        // FFmpeg contexts itself: only a call that truly never returns leaks,
        // and it leaks alone.
        release.send(()).expect("the worker is gone");
        let deadline = Instant::now() + Duration::from_secs(10);
        while stuck::exits() == before {
            assert!(
                Instant::now() < deadline,
                "the detached worker never returned"
            );
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// A seek must not hold the caller while the decoder is stuck.
    ///
    /// The worker is parked where `receive_frame` would spin, which is exactly
    /// the case the old contract waited out: `seek` blocked for an
    /// acknowledgement with a 5 s deadline, so one slider step on such a file
    /// froze the whole window. The seek now returns once queued, and nothing
    /// from the replaced timeline is presentable until the worker applies it.
    #[test]
    fn a_stuck_decode_call_does_not_hold_a_seek() {
        let _serial = stuck::lock();
        let (parked, release) = stuck::arm();
        let target = 1_500_000;
        let session = MediaSession::open(OpenConfig::new(fixture("long_h264.mp4")))
            .expect("the mp4 fixture opens");
        parked
            .recv_timeout(Duration::from_secs(10))
            .expect("the worker never reached the decode call");

        let started = Instant::now();
        session
            .seek(target)
            .expect("a seek must be accepted while the worker is parked");
        let elapsed = started.elapsed();
        eprintln!("seek returned in {elapsed:?} with the decoder parked");
        assert!(
            elapsed < Duration::from_millis(500),
            "a seek blocked for {elapsed:?} while the decoder was stuck"
        );
        assert!(
            session.poll_video(4).is_empty(),
            "no frame may be delivered while the seek is in flight"
        );

        // Releasing the call lets the worker reach the command queue, apply the
        // seek and decode past the target.
        release.send(()).expect("the worker is gone");
        let deadline = Instant::now() + Duration::from_secs(10);
        let frame = loop {
            assert!(
                Instant::now() < deadline,
                "the seek never applied: no frame arrived"
            );
            if let Some(frame) = session.poll_video(4).into_iter().next() {
                break frame;
            }
            thread::sleep(Duration::from_millis(5));
        };
        assert!(
            frame.pts_us >= target,
            "a frame from before the target was delivered: {} < {target}",
            frame.pts_us
        );
    }
}
