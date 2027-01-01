class_name TextRead
extends RefCounted
## One definition of the capped untrusted-path read.
##
## A pane's path can come from an untrusted layout/profile (or a typo), so
## every read is gated the same way: absolute real paths only (not a Godot
## `res://`/`user://` scheme, which Godot calls absolute), the path must be a
## regular file, and at most [constant DEFAULT_MAX_BYTES] is read — the reader
## runs on the GUI thread.
##
## `FileAccess.file_exists` is the path-type gate on Godot 4.7.2 — measured:
## false for directories, character devices (`/dev/zero`) and FIFOs, even when
## reached through a symlink, true only for regular files (symlinks to regular
## files included) — so a non-regular path never reaches `open` (which on a
## FIFO would block the GUI thread until a writer appears). `get_size()`
## returns -1 for anything non-regular.

## Largest read any pane performs. `code_viewer` and the wiki pane share it.
const DEFAULT_MAX_BYTES := 1 << 20

## Why [method read_prefix] refused a path; `reason` is `""` on success.
## `file_exists` is the regular-file gate, so a FIFO, device or socket reports
## [constant FAILURE_MISSING] beside an absent file; a directory is told apart
## before that check.
const FAILURE_EMPTY := "empty"
const FAILURE_NOT_ABSOLUTE := "not-absolute"
const FAILURE_DIRECTORY := "directory"
const FAILURE_MISSING := "missing"
const FAILURE_BAD_SIZE := "bad-size"
const FAILURE_OPEN := "open-failed"

## Read at most `cap` bytes of `path`.
##
## Returns `{"ok": bool, "text": String, "truncated": bool, "size": int,
## "reason": String}`. `ok` is false — with no read attempted — for a
## non-absolute path, a non-regular file, a bad size, or a failed open, and
## `reason` then names which `FAILURE_*` it was. `text` decodes a torn UTF-8
## tail by hand when the cap landed inside a sequence. The buffer read is always
## bounded to `cap + 1` bytes, eliminating uncapped reads on dynamic files or
## concurrent writes.
static func read_prefix(path: String, cap: int = DEFAULT_MAX_BYTES) -> Dictionary:
	if path == "":
		return _failure(FAILURE_EMPTY)
	if not BasePersistenceManager.is_real_absolute_path(path):
		return _failure(FAILURE_NOT_ABSOLUTE)
	if not FileAccess.file_exists(path):
		if DirAccess.dir_exists_absolute(path):
			return _failure(FAILURE_DIRECTORY)
		return _failure(FAILURE_MISSING)
	var size := FileAccess.get_size(path)
	if size < 0:
		return _failure(FAILURE_BAD_SIZE)
	var f := FileAccess.open(path, FileAccess.READ)
	if not f:
		return _failure(FAILURE_OPEN)
	var safe_cap := maxi(0, cap)
	var raw := f.get_buffer(safe_cap + 1)
	f.close()
	var truncated := raw.size() > safe_cap
	var bytes := raw.slice(0, safe_cap) if truncated else raw
	var text := _decode_utf8_prefix(bytes)
	var reported_size := maxi(size, raw.size())
	return {"ok": true, "text": text, "truncated": truncated, "size": reported_size,
		"reason": ""}

static func _failure(reason: String) -> Dictionary:
	return {"ok": false, "text": "", "truncated": false, "size": 0, "reason": reason}

## Decode at most `cap` bytes, cutting a UTF-8 sequence the cap landed inside
## so the text does not end on a replacement glyph.
static func _decode_utf8_prefix(bytes: PackedByteArray) -> String:
	var size := bytes.size()
	var cut := size
	# Walk back over every trailing continuation byte to the lead of the last
	# sequence; if that sequence is incomplete, drop it as well. A valid
	# sequence has at most 3 continuation bytes, so walking past that only
	# crosses stray continuation bytes that must be dropped anyway.
	while cut > 0 and (bytes[cut - 1] & 0xC0) == 0x80:
		cut -= 1
	if cut > 0:
		var lead_index := cut - 1
		var lead: int = bytes[lead_index]
		var need := 1
		if lead & 0xE0 == 0xC0:
			need = 2
		elif lead & 0xF0 == 0xE0:
			need = 3
		elif lead & 0xF8 == 0xF0:
			need = 4
		# Keep a 2/3/4-byte sequence only when it is the whole tail; otherwise
		# drop the lead rather than keep stray continuation bytes. A
		# single-byte char (`need == 1`) already stops before the strays.
		if need > 1:
			cut = size if size - lead_index == need else lead_index
	return bytes.slice(0, cut).get_string_from_utf8()

## The one truncation notice: what a reader is told when a cap — this read's,
## or the renderer's own input cap — means the screen holds less than the
## document. A bare sentence, because the caller decides where it goes (the
## text panes append it to the text, `MarkdownView` shows it above the body as
## its banner), and bracket-free, because that banner renders it through
## `append_text` on a BBCode label.
static func truncation_notice(cap: int, total: int) -> String:
	return "… truncated: showing the first %s of %s …" % [
		String.humanize_size(cap), String.humanize_size(total),
	]
