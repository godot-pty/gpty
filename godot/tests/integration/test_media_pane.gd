extends GutTest
# The media pane plays the local formats MediaFiles names, refuses everything
# else before a decoder sees it, and carries its path through layout state.
#
# Audio playback is asserted on the player itself (`playing`), not on a status
# string: Godot's audio driver is Dummy in this suite. Video is decoded by the
# pinned FFmpeg backend and asserted on the texture it produces (the dummy
# renderer still creates ImageTextures), so both halves are observable without
# a display. The `.ogv` fixture is a five-second synthetic test pattern + sine
# tone; the `.mp4` comes from the media crate's generated fixtures. The WAV is
# generated here so no second binary asset is needed.

var _tmp: String

## Presentations are counted through a subclass: `ImageTexture.get_image()`
## returns the image the texture was *created* with, so a later `update()` is
## invisible to a readback in the dummy renderer.
class CountingPane extends MediaPane:
	var presented_pts: Array[int] = []

	func _present_video(frame: Dictionary) -> void:
		presented_pts.append(int(frame.get("pts_us", -1)))
		super._present_video(frame)


func before_each():
	MockAutoloads.setup()
	_tmp = TestPaths.fresh_dir("media_pane_probe")


func after_each():
	TestPaths.remove_tree(_tmp)
	MockAutoloads.teardown()


func _make_pane() -> MediaPane:
	var pane := MediaPane.new()
	add_child_autofree(pane)
	return pane


func _wav(name := "tone.wav") -> String:
	var path := _tmp.path_join(name)
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_8_BITS
	stream.mix_rate = 8000
	stream.stereo = false
	var data := PackedByteArray()
	data.resize(8000)
	data.fill(128)
	stream.data = data
	assert_eq(stream.save_to_wav(path), OK, "the test must be able to write its WAV")
	return path


func _ogv() -> String:
	var path := ProjectSettings.globalize_path("res://tests/fixtures/media/pattern.ogv")
	assert_true(FileAccess.file_exists(path), "the video fixture must be readable")
	return path


func _mp4() -> String:
	var path := ProjectSettings.globalize_path("res://") \
		.path_join("../crates/gpty-media/tests/fixtures/h264.mp4").simplify_path()
	assert_true(FileAccess.file_exists(path), "the MP4 fixture must be readable")
	return path


## Wait for the first decoded frame. The backend opens/probes on its own
## thread, so the pane needs a few frames even for a tiny file.
func _await_video(pane: MediaPane, budget := 300) -> bool:
	for _i in budget:
		if pane._video_surface.texture != null:
			return true
		await get_tree().process_frame
	return false


## Wait until the first PCM chunk has started the generator.
func _await_audio(pane: MediaPane, budget := 300) -> bool:
	for _i in budget:
		if pane._audio_playing and pane._audio_playback != null:
			return true
		await get_tree().process_frame
	return false


func _long_mp4() -> String:
	var path := ProjectSettings.globalize_path("res://") \
		.path_join("../crates/gpty-media/tests/fixtures/long_h264.mp4").simplify_path()
	assert_true(FileAccess.file_exists(path), "the long MP4 fixture must be readable")
	return path


func _av_mp4() -> String:
	var path := ProjectSettings.globalize_path("res://") \
		.path_join("../crates/gpty-media/tests/fixtures/av_h264_aac.mp4").simplify_path()
	assert_true(FileAccess.file_exists(path), "the A/V fixture must be readable")
	return path


func test_pane_type_is_media():
	assert_eq(MediaPane.new()._pane_type(), "media", "the registry key is the discriminator")
	MediaPane.new().free()


func test_a_fresh_pane_is_idle():
	var pane := _make_pane()
	assert_false(pane._video_surface.visible)
	assert_true(pane._placeholder.visible)
	assert_string_contains(pane._placeholder_hint.text, "pane settings")
	assert_eq(pane.file_path, "")


func test_an_audio_file_loads_and_plays():
	var pane := _make_pane()
	var path := _wav()
	pane.load_media(path)
	assert_true(await _await_audio(pane), "no PCM chunk reached the generator")

	assert_eq(pane.file_path, path, "a played file is the pane's file")
	assert_eq(pane._kind, MediaFiles.AUDIO)
	assert_true(pane._audio.playing, "the pane must actually start the generator")
	assert_not_null(pane._audio_playback)
	assert_false(pane._video_surface.visible)
	assert_string_contains(pane._placeholder_title.text, "tone.wav")
	assert_string_contains(pane._status.text, "Playing")

func test_audio_scope_peaks_buckets_per_frame_maxima():
	# 32 stereo frames: the left channel rises 0/32 .. 31/32, the right holds 0.01.
	var samples := PackedFloat32Array()
	for f in 32:
		samples.append(float(f) / 32.0)
		samples.append(0.01)
	var p := AudioScope.peaks(samples, 2, 16)
	assert_eq(p.size(), 16, "16 bars requested")
	assert_almost_eq(p[0], 1.0 / 32.0, 0.001, "bar 0 peaks at frame 1's left")
	assert_almost_eq(p[15], 31.0 / 32.0, 0.001, "the last bar peaks at the last frame")
	assert_gt(p[15], 0.01, "the max is across channels, not the first channel")

func test_audio_scope_peaks_clamps_the_bar_count():
	var samples := PackedFloat32Array()
	samples.resize(64)
	samples.fill(0.5)
	assert_eq(AudioScope.peaks(samples, 1, 4).size(), 16, "below the floor clamps to 16")
	assert_eq(AudioScope.peaks(samples, 1, 500).size(), 96, "above the ceiling clamps to 96")
	assert_eq(AudioScope.peaks(PackedFloat32Array(), 2, 48).size(), 48,
		"empty samples still answer the bar count")
	assert_eq(AudioScope.peaks(samples, 0, 48).size(), 48, "zero channels is empty, not a crash")

func test_audio_scope_frame_bars_keep_the_frame_size():
	assert_eq(AudioScope.frame_bars(0), 0, "an empty frame draws nothing")
	assert_eq(AudioScope.frame_bars(8), 8,
		"a short frame draws its own bars instead of indexing past them")
	assert_eq(AudioScope.frame_bars(500), AudioScope.BARS_MAX, "the ceiling still clamps")

func test_a_resumed_or_cleared_scope_drops_the_pin():
	var scope := AudioScope.new()
	add_child_autofree(scope)
	var frame := PackedFloat32Array()
	frame.resize(32)
	frame.fill(0.5)
	scope.pin_peaks(frame)
	scope.push_peaks(frame)
	assert_eq(scope._ring.size(), 1, "a pinned scope ignores new chunks")
	scope.set_playing(true)
	scope.push_peaks(frame)
	assert_eq(scope._ring.size(), 2, "resuming playback unpins the scope")
	scope.pin_peaks(frame)
	scope.push_peaks(frame)
	assert_eq(scope._ring.size(), 1, "a second pin freezes again")
	scope.clear()
	assert_eq(scope._ring.size(), 0, "a reset clears the frame")
	scope.push_peaks(frame)
	assert_eq(scope._ring.size(), 1, "and the next chunk is accepted")

func test_an_audio_file_shows_the_waveform_and_video_hides_it():
	var pane := _make_pane()
	pane.load_media(_wav())
	assert_true(await _await_audio(pane), "audio started")
	assert_true(pane._scope.visible, "audio-only shows the scope")
	assert_false(pane._scope._ring.is_empty(), "a decoded chunk pushed peaks")
	var video := _make_pane()
	video.load_media(_ogv())
	assert_true(await _await_video(video), "video rendered")
	assert_false(video._scope.visible, "video hides the scope")

func test_pausing_the_audio_stops_the_scope_redraw():
	var pane := _make_pane()
	pane.load_media(_wav())
	assert_true(await _await_audio(pane))
	assert_true(pane._scope.is_processing(), "a playing scope runs its redraw clock")
	pane._toggle_pause()
	assert_false(pane._scope.is_processing(), "pause stops the redraw clock")
	assert_false(pane._scope._ring.is_empty(), "pause keeps the last frame")
	pane._toggle_pause()
	assert_true(pane._scope.is_processing(), "resume restarts the clock")

func test_hiding_the_audio_scope_stops_the_redraw_clock():
	var scope := AudioScope.new()
	add_child_autofree(scope)
	scope.set_playing(true)
	assert_true(scope.is_processing(), "a playing visible scope runs its clock")
	scope.hide()
	assert_false(scope.is_processing(), "a hidden scope costs no per-frame work")
	scope.show()
	assert_true(scope.is_processing(), "showing it restores the clock")
	scope.set_playing(false)

func test_pin_audio_scope_freezes_the_waveform():
	var pane := _make_pane()
	var p := PackedFloat32Array()
	p.resize(48)
	p.fill(0.5)
	pane.pin_audio_scope(p)
	assert_true(pane._scope.visible, "the pinned scope is shown")
	assert_false(pane._scope.is_processing(), "a pinned scope costs no per-frame work")
	assert_eq(pane._scope._ring.size(), 1, "the pin holds one frame")

func test_an_mp4_video_loads_and_renders_a_frame():
	var pane := _make_pane()
	var path := _mp4()
	pane.load_media(path)
	assert_true(await _await_video(pane), "no decoded frame reached the texture")

	assert_eq(pane.file_path, path)
	assert_eq(pane._kind, MediaFiles.VIDEO)
	assert_true(pane._video_surface.visible, "a video uses the texture surface")
	assert_false(pane._placeholder.visible)
	assert_not_null(pane._backend, "video decode goes through GptyMedia")
	assert_not_null(pane._video_surface.texture)
	assert_eq(pane._video_surface.texture.get_width(), 64)
	assert_eq(pane._video_surface.texture.get_height(), 48)
	assert_true(pane._status.visible)


func test_an_av_file_feeds_both_surfaces():
	var pane := _make_pane()
	pane.load_media(_av_mp4())
	assert_true(await _await_video(pane), "no video frame arrived")
	assert_true(await _await_audio(pane), "no audio chunk arrived")
	assert_not_null(pane._video_surface.texture)
	assert_true(pane._audio.playing)
	assert_not_null(pane._audio_playback)


func test_volume_and_mute_apply_to_the_player():
	var pane := _make_pane()
	pane.load_media(_wav())
	assert_true(await _await_audio(pane))
	pane.apply_settings({"volume_db": -6.0, "muted": true})
	assert_eq(pane.volume_db, -6.0)
	assert_almost_eq(pane._audio.volume_db, -80.0, 0.01)
	pane.apply_settings({"volume_db": -6.0, "muted": false})
	assert_almost_eq(pane._audio.volume_db, -6.0, 0.01)


func test_theora_video_uses_the_same_backend():
	var pane := _make_pane()
	pane.load_media(_ogv())
	assert_true(await _await_video(pane), "no Theora frame reached the texture")
	assert_not_null(pane._backend)
	assert_eq(pane._kind, MediaFiles.VIDEO)
	assert_not_null(pane._video_surface.texture)


func test_an_unsupported_extension_is_refused_before_a_decoder():
	var pane := _make_pane()
	var path := _tmp.path_join("payload.gd")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("extends Node")
	f.close()
	pane.load_media(path)

	assert_eq(pane.file_path, "", "a refused path must not become the pane's file")
	assert_eq(pane._kind, "")
	assert_string_contains(pane._placeholder_hint.text, "Unsupported media format")


func test_a_relative_path_is_refused():
	var pane := _make_pane()
	pane.load_media("tone.wav")
	assert_eq(pane.file_path, "")
	assert_string_contains(pane._placeholder_hint.text, "must be absolute")


func test_a_remote_url_is_refused():
	var pane := _make_pane()
	pane.load_media("https://example.com/clip.ogg")
	assert_eq(pane.file_path, "")
	assert_string_contains(pane._placeholder_hint.text, "Remote media is not supported")


func test_a_missing_file_is_refused_without_clearing_the_pane_silently():
	var pane := _make_pane()
	pane.load_media(_tmp.path_join("missing.wav"))
	assert_eq(pane.file_path, "")
	assert_string_contains(pane._placeholder_hint.text, "not found")


func test_clearing_the_path_returns_to_idle():
	var pane := _make_pane()
	pane.load_media(_wav())
	assert_true(await _await_audio(pane))
	assert_true(pane._audio.playing)
	pane.load_media("")
	assert_eq(pane.file_path, "")
	assert_false(pane._audio.playing)
	assert_true(pane._placeholder.visible)
	assert_string_contains(pane._placeholder_hint.text, "pane settings",
		"clearing the field is idle, not a decode failure")


func test_a_bad_path_stops_the_previous_playback():
	var pane := _make_pane()
	pane.load_media(_wav())
	assert_true(await _await_audio(pane))
	assert_true(pane._audio.playing)

	pane.load_media(_tmp.path_join("missing.wav"))

	assert_false(pane._audio.playing, "a refused replacement must not keep playing")
	assert_null(pane._audio.stream, "the old stream is released")
	assert_eq(pane._kind, "")
	assert_false(pane._status.visible)


func test_apply_settings_loads_the_path():
	var pane := _make_pane()
	var path := _wav()
	pane.apply_settings({"file_path": path})
	assert_eq(pane.file_path, path)
	assert_true(await _await_audio(pane))
	assert_true(pane._audio.playing)


func test_an_unrelated_setting_does_not_restart_playback():
	var pane := _make_pane()
	var path := _wav()
	pane.load_media(path)
	assert_true(await _await_audio(pane))
	var stream: AudioStream = pane._audio.stream
	pane.apply_settings({"pane_name": "Renamed", "font_size": 18, "file_path": path})
	assert_true(pane._audio.stream == stream,
		"the same path must not reach the decoder again for a name/font edit")
	assert_true(pane._audio.playing)
	assert_eq(pane.pane_name, "Renamed")


func test_transport_pause_and_seek_are_reported():
	var pane := _make_pane()
	pane.load_media(_long_mp4())
	assert_true(await _await_video(pane))

	var doc = pane.status_document()
	assert_true(doc is Dictionary, "a playing media pane has a status document")
	assert_eq(doc["kind"], MediaFiles.VIDEO)
	assert_gt(doc["duration_us"], 1_000_000)
	assert_false(doc["paused"])

	pane._toggle_pause()
	assert_true(pane._paused)
	var paused_doc = pane.status_document()
	assert_true(paused_doc["paused"])
	var frozen = int(paused_doc["position_us"])
	await get_tree().process_frame
	assert_eq(int(pane.status_document()["position_us"]), frozen,
		"a paused media clock must not advance")

	pane._toggle_pause()
	assert_false(pane._paused)
	pane._seek_to(1_500_000)
	# The seek no longer blocks until the worker applies it, so the reported
	# position moves on the worker's next packet rather than by return.
	var deadline := Time.get_ticks_msec() + 8000
	var after = pane.status_document()
	while after is Dictionary and int(after["position_us"]) < 1_400_000 \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		after = pane.status_document()
	assert_true(after is Dictionary)
	assert_gte(int(after["position_us"]), 1_400_000, "seek must move the transport position")
	assert_false(after["paused"])


func test_loop_restarts_a_finished_file():
	var pane := _make_pane()
	pane.loop_enabled = true
	pane.load_media(_mp4())
	assert_true(await _await_video(pane))
	var restarted := false
	for _i in 600:
		if pane._loop_count > 0:
			restarted = true
			break
		await get_tree().process_frame
	assert_true(restarted, "the loop must seek back and restart the clip")
	assert_false(pane._finished)


func test_layout_state_carries_the_file_path():
	var pane := _make_pane()
	var path := _wav()
	pane.load_media(path)
	pane.loop_enabled = true
	var state := pane._get_layout_state()
	assert_eq(state.get("type"), "media")
	assert_eq(state.get("file_path"), path)
	assert_true(state.get("loop"), "loop is pane state carried by the tile")


func test_it_does_not_accept_routed_content():
	var pane := _make_pane()
	assert_false(pane.can_receive_content({}), "a media pane is not a concept receiver")
	assert_false(pane.receive_content("text", {}))


## `long_h264.mp4` is 6 frames at 2 fps (PTS 0, 0.5 … 2.5 s). The decoder
## produces them faster than real time; by the 1.6 s mark the first four are
## due. A fixed drain count followed by "keep the newest four" discarded the
## 0.5 s frame and every frame before the clip's last four, so the surface
## stayed on the first picture while audio advanced.
func test_video_presents_frames_in_order_instead_of_only_the_clip_tail():
	var pane := CountingPane.new()
	add_child_autofree(pane)
	await get_tree().process_frame
	pane.load_media(_long_mp4())
	var deadline := Time.get_ticks_msec() + 8000
	while pane._media_clock_us() < 1_600_000 and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	assert_gte(pane._media_clock_us(), 1_600_000, "the media clock must start")
	assert_gte(pane.presented_pts.size(), 4, "the picture must advance past the first frame")
	assert_eq(pane.presented_pts.slice(0, 4), [0, 500_000, 1_000_000, 1_500_000],
		"frames are presented in order, not only from the backlog's tail")


## A seek during playback must stop the generator before discarding samples:
## its `clear_buffer` refuses while the playback is active (paused included).
func test_seek_while_audio_plays_restarts_playback():
	var pane := _make_pane()
	pane.load_media(_av_mp4())
	assert_true(await _await_audio(pane), "audio playback must start")

	pane._seek_to(0)
	var deadline := Time.get_ticks_msec() + 8000
	while (not pane._audio_playing or pane._media_clock_us() < 100_000) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	assert_true(pane._audio_playing, "audio playback must restart after the seek")
	assert_gte(pane._media_clock_us(), 100_000, "the media clock must resume")
