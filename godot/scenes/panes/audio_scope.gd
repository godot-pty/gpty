class_name AudioScope
extends Control
## Audio-only media's waveform: mirrored bars drawn from the decoded PCM's
## per-frame absolute maxima. Chrome, not input — no focus stop, no text. The
## redraw is clocked by the audio itself (a 30 Hz accumulator while playing and
## visible), never by an idle timer; pause keeps the last frame and a capture
## pins it.

const BARS_MIN := 16
const BARS_MAX := 96
const REDRAW_HZ := 30.0

## Recent chunks' peak frames, newest last, bounded to BARS_MAX. Only the
## newest frame is drawn today; the bounded ring is kept for a future
## multi-frame/scrolling waveform and caps memory over a long play.
var _ring: Array[PackedFloat32Array] = []
var _playing := false
var _pinned := false
var _redraw_accum := 0.0

func _ready():
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	accessibility_name = "Audio waveform"
	visibility_changed.connect(_sync_process)
	set_process(false)

## Bucket interleaved samples into `bars` per-frame absolute maxima (the max
## across channels). `bars` clamps to 16..96. Pure: reads no node state.
static func peaks(samples: PackedFloat32Array, channels: int, bars: int) -> PackedFloat32Array:
	var n := clampi(bars, BARS_MIN, BARS_MAX)
	var out := PackedFloat32Array()
	out.resize(n)
	if channels <= 0 or samples.is_empty():
		return out
	var frames := int(samples.size() / channels)
	if frames <= 0:
		return out
	for b in n:
		var start := int(float(frames) * b / n)
		var end := int(float(frames) * (b + 1) / n)
		var peak := 0.0
		for f in range(start, end):
			for c in channels:
				var v := absf(samples[f * channels + c])
				if v > peak:
					peak = v
		out[b] = peak
	return out

## Push one decoded chunk's peaks into the ring (newest last). A pinned capture
## holds still; otherwise the redraw rides the audio clock, not this call.
func push_peaks(p: PackedFloat32Array) -> void:
	if _pinned:
		return
	_ring.append(p)
	if _ring.size() > BARS_MAX:
		_ring.pop_front()

## Run the redraw accumulator only while playing and visible; a hidden or paused
## scope costs no per-frame work. Resuming playback drops a capture pin: a pin
## freezes one shot, it never latches the scope for the pane's life.
func set_playing(on: bool) -> void:
	_playing = on
	if on:
		_pinned = false
	if not on:
		_redraw_accum = 0.0
	_sync_process()

func _sync_process() -> void:
	set_process(_playing and not _pinned and is_visible_in_tree())

func _process(delta):
	if _pinned or not _playing or not is_visible_in_tree():
		return
	_redraw_accum += delta
	if _redraw_accum >= 1.0 / REDRAW_HZ:
		_redraw_accum = 0.0
		queue_redraw()

## Drop the history (seek/reset): the next chunk draws a fresh waveform. A
## capture pin is dropped too, so the pane's waveform comes back after a reset.
func clear() -> void:
	_ring.clear()
	_pinned = false
	_redraw_accum = 0.0
	_sync_process()
	queue_redraw()

## Freeze a capture on `p`: the ring holds one frame and the clock stops. A
## reset (`clear`) or resumed playback (`set_playing(true)`) releases the pin.
func pin_peaks(p: PackedFloat32Array) -> void:
	_ring = [p]
	_pinned = true
	set_process(false)
	queue_redraw()

## Bars drawn for a peak frame of `count` entries: all of them, never more than
## BARS_MAX. A short pinned frame draws its own bars; clamping it *up* to the
## floor would index past the frame.
static func frame_bars(count: int) -> int:
	return clampi(count, 0, BARS_MAX)

func _draw():
	if _ring.is_empty():
		return
	var latest: PackedFloat32Array = _ring[_ring.size() - 1]
	var bars := frame_bars(latest.size())
	if bars <= 0 or size.x <= 0.0 or size.y <= 2.0:
		return
	var accent: Color = UiPalette.active().ACCENT
	var ink := Color(accent, 0.9)
	var baseline := floorf(size.y * 0.5)
	var half := baseline - 1.0
	var slot := size.x / bars
	var bar_w := maxf(2.0, floorf(slot) - 2.0)
	draw_rect(Rect2(0.0, baseline, size.x, 1.0), Color(accent, 0.35))
	for b in bars:
		var v := clampf(latest[b], 0.0, 1.0)
		var h := v * half
		if h <= 0.0:
			continue
		var x := b * slot + (slot - bar_w) * 0.5
		draw_rect(Rect2(x, baseline - h, bar_w, h * 2.0), ink)
