class_name MediaFiles
extends RefCounted
# One closed table: which local files the media pane can play, and the path
# gate every caller uses before a decoder sees a name.
#
# The table is an allowlist, not a sniff. A path can arrive from a layout or
# profile tile (untrusted file input), so nothing here hands it to
# `ResourceLoader.load`: a `.gd` or `.tscn` behind a media extension would be
# loaded as code. The pane builds a typed stream instead (Theora for video,
# the Ogg/MP3/WAV loaders for audio), and only after `check` has answered.
#
# Remote/URL playback is deliberately absent — a separate trust boundary and a
# later roadmap item. `res://`/`user://` are project schemes rather than local
# absolute paths, so they are refused with the other remote-looking paths.
#
# Adding a format is one entry here plus a case in the pane's loader; the
# extension list is also what the file tree consults to choose the pane.

## Video containers the Rust backend demuxes. The backend decodes H.264,
## H.265, VP8/9, AV1 and Theora; `.ogv` moved here with the video-rendering
## item, so there is no second (native VideoStreamPlayer) video path.
const VIDEO_EXTENSIONS: Array[String] = [
	"ogv", "mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts",
]

## Audio containers the Rust backend demuxes. The pane feeds decoded PCM into
## an AudioStreamGenerator, so this is the backend's audio matrix rather than
## Godot's three native loaders.
const AUDIO_EXTENSIONS: Array[String] = [
	"ogg", "oga", "opus", "mp3", "wav", "flac", "m4a", "aac",
]

const VIDEO := "video"
const AUDIO := "audio"

## A file name is file-supplied text (a layout can carry any path), so the
## display form is bounded: the pane's status line stays short, its title
## ellipsizes inside its own fixed width, and the settings row still shows the
## full path.
const MAX_DISPLAY_NAME := 120

## The name to show for `path`: its base name, ellipsized past the cap.
static func display_name(path: String) -> String:
	var name := path.get_file()
	if name == "":
		name = path
	if name.length() > MAX_DISPLAY_NAME:
		name = name.left(MAX_DISPLAY_NAME) + "…"
	return name

## The stream kind `path` names, or "" when the table does not know it.
## Extension-only: this is the routing decision, and `check` adds the path
## and file gates on top.
static func kind_for(path: String) -> String:
	var ext := path.get_extension().to_lower()
	if ext in VIDEO_EXTENSIONS:
		return VIDEO
	if ext in AUDIO_EXTENSIONS:
		return AUDIO
	return ""

## The pane type that plays `path`, or "" when the file tree must keep its
## confirm-then-system path. Mirrors `ViewableFiles.viewer_for`.
static func pane_for(path: String) -> String:
	return "media" if kind_for(path) != "" else ""

## True when `path` starts in the Windows network, device or verbatim
## namespace: `\\host\share`, `\\.\device`, `\\?\...`, with either separator.
## Windows accepts these as absolute, but the first filesystem touch can start
## an SMB connect or a device open with no timeout, so `check` refuses them
## before `FileAccess.file_exists` can call one.
static func is_windows_share_or_device_path(path: String) -> bool:
	if path.length() < 2:
		return false
	var first := path.unicode_at(0)
	var second := path.unicode_at(1)
	var sep_first := first == 92 or first == 47  # `\` or `/`
	var sep_second := second == 92 or second == 47
	return sep_first and sep_second

## Why `path` cannot be played, as `{kind, error}` with `error` empty when it
## can. The message is written for the pane's own status text, so it names the
## exact reason instead of a generic refusal.
static func check(path: String) -> Dictionary:
	var trimmed := path.strip_edges()
	if trimmed == "":
		return {"kind": "", "error": ""}
	if trimmed.contains("://") and not trimmed.begins_with("res://") \
			and not trimmed.begins_with("user://"):
		return {
			"kind": "",
			"error": "Remote media is not supported — choose a local file.",
		}
	# A Windows UNC share, device or verbatim name is absolute to Godot and to
	# Rust but its first stat/FileAccess can block in an SMB connect or driver.
	# Refuse it before `is_real_absolute_path`/`file_exists` touch the path.
	if OS.get_name() == "Windows" and is_windows_share_or_device_path(trimmed):
		return {
			"kind": "",
			"error": "Network and device media paths are not supported — choose a local file.",
		}
	# A scheme (`res://`, `user://`) is absolute to Godot and virtual to the
	# decoder, so the gate is the same real-path predicate the text panes use.
	if not BasePersistenceManager.is_real_absolute_path(trimmed):
		return {"kind": "", "error": "Media path must be absolute."}
	var kind := kind_for(trimmed)
	if kind == "":
		return {
			"kind": "",
			"error": "Unsupported media format. Supported: %s." % supported_text(),
		}
	# `file_exists` is Godot 4.7's regular-file check (false for directories,
	# devices and FIFOs), so a planted FIFO never reaches a decoder — the same
	# gate the text panes apply before `FileAccess.open`.
	if not FileAccess.file_exists(trimmed):
		return {
			"kind": "",
			"error": "Media file not found (or not a regular file): %s" % display_name(trimmed),
		}
	return {"kind": kind, "error": ""}

## The formats line, derived from the two tables so a new extension cannot
## leave the refusal message stale.
static func supported_text() -> String:
	var video := ""
	for ext in VIDEO_EXTENSIONS:
		video += ("" if video == "" else ", ") + "." + ext
	var audio := ""
	for ext in AUDIO_EXTENSIONS:
		audio += ("" if audio == "" else ", ") + "." + ext
	return "video %s; audio %s" % [video, audio]
