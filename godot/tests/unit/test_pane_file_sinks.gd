extends GutTest
# Pane file sinks: the code viewer's read cap and path-type gate, and the file
# tree's confirmation before a name reaches the system's default handler.

var _tmp: String
# The system handler is one process-global seam; a test that replaces it puts
# it back, so no later suite inherits the recorder.
var _opened: Array = []
var _copied: Array = []
var _open_result: Error = OK
var _saved_open: Callable
var _saved_copy: Callable


func before_each():
	MockAutoloads.setup()
	_tmp = TestPaths.fresh_dir("file_sink_probe")
	_saved_open = ExternalLink.open_external
	_saved_copy = ExternalLink.copy_text
	_opened.clear()
	_copied.clear()
	_open_result = OK
	ExternalLink.open_external = _record_open
	ExternalLink.copy_text = _record_copy


func after_each():
	ExternalLink.open_external = _saved_open
	ExternalLink.copy_text = _saved_copy
	TestPaths.remove_tree(_tmp)
	MockAutoloads.teardown()


func _record_open(uri: String) -> Error:
	_opened.append(uri)
	return _open_result


func _record_copy(text: String) -> void:
	_copied.append(text)


func _write(path: String, text: String) -> String:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	return path


func _make_viewer() -> CodeViewerPane:
	var pane := CodeViewerPane.new()
	add_child_autofree(pane)
	return pane


func _make_tree(root: String) -> FileTreePane:
	var pane := FileTreePane.new()
	pane.root_path = root
	add_child_autofree(pane)
	return pane


func _item_named(tree: Tree, name: String) -> TreeItem:
	for item in tree.get_root().get_children():
		if item.get_text(0) == name:
			return item
	return null


func _dialogs_of(node: Node) -> Array:
	var found := []
	for child in node.get_children():
		if child is ConfirmationDialog:
			found.append(child)
	return found


## Collect `request_pane` emissions as `[type, settings]` pairs. The captured
## Array is shared by reference, so the lambda appends where the test reads.
func _requests(pane: FileTreePane) -> Array:
	var requests := []
	pane.request_pane.connect(func(type_name: String, settings: Dictionary):
		requests.append([type_name, settings])
	)
	return requests


func _decode_uri(uri: String) -> String:
	var raw := uri.trim_prefix(FileTreePane.OPEN_SCHEME)
	var decoded := PackedStringArray()
	for segment in raw.split("/", true):
		decoded.append(segment.uri_decode())
	return "/".join(decoded)


func _activate(pane: FileTreePane, name: String) -> TreeItem:
	var item := _item_named(pane._tree, name)
	if item == null:
		assert_not_null(item, "the tree must list " + name)
		return null
	item.select(0)
	pane._tree.emit_signal("item_activated")
	return item

# ── Code viewer: read cap ──────────────────────────────────────────────

## A file that reads successfully with zero bytes is still an open document:
## a blank editor, not the "No file open" surface that would tell the reader to
## open a file the pane already holds.
func test_an_empty_file_shows_a_blank_editor_not_the_empty_state():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _write(_tmp.path_join("empty.txt"), "")
	pane.load_file(path)

	assert_eq(pane.file_path, path)
	assert_eq(pane._content, "")
	assert_eq(pane._problem, {}, "the read succeeded")
	assert_false(pane._empty.visible, "an open empty file is not 'No file open'")
	assert_true(pane._editor.visible, "the document shows as a blank editor")
	assert_eq(pane._editor.text, "")
	assert_true(pane._toolbar.visible)
	assert_false(pane._reload_button.disabled, "Reload still re-reads the empty file")

## A file holding only a stray UTF-8 continuation byte decodes to nothing, but
## the read succeeded: the same blank-editor state, not a read failure.
func test_a_file_that_decodes_to_nothing_shows_a_blank_editor():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _tmp.path_join("stray.bin")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(PackedByteArray([0x80]))
	f.close()
	pane.load_file(path)

	assert_eq(pane.file_path, path)
	assert_eq(pane._content, "")
	assert_eq(pane._problem, {}, "a dropped torn sequence is not a read failure")
	assert_false(pane._empty.visible)
	assert_true(pane._editor.visible)
	assert_true(pane._toolbar.visible)
	assert_false(pane._reload_button.disabled)

func test_small_file_loads_in_full():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _write(_tmp.path_join("small.rs"), "fn main() {}\n")
	pane.load_file(path)
	assert_eq(pane.file_path, path)
	assert_eq(pane._content, "fn main() {}\n")
	assert_false(pane._content.contains("truncated"))
	# The load must reach the view refresh: a broken comment-delimiter call
	# used to abort `load_file` after setting the text, leaving the pane on
	# the previous file's view (the toggle stayed visible for a code file).
	assert_false(pane._view_toggle.visible, "a code file must not offer the Markdown toggle")
	assert_true(pane._editor.visible)

func test_file_over_the_cap_is_truncated_with_a_notice():
	var pane := _make_viewer()
	await get_tree().process_frame
	var cap: int = TextRead.DEFAULT_MAX_BYTES
	var path := _write(_tmp.path_join("huge.txt"), "a".repeat(cap + 4096))
	pane.load_file(path)
	assert_eq(pane.file_path, path, "a truncated file is still shown (with a notice)")
	assert_true(pane._content.contains("truncated"), "the notice must be visible in the pane")
	assert_true(pane._content.begins_with("aaa"), "the head of the file is still shown")
	assert_lte(pane._content.length(), cap + 128, "the read must stop at the cap")

## The cap lands inside a UTF-8 sequence as often as not; the tail must be cut
## cleanly instead of arriving as a replacement glyph.
func test_torn_utf8_at_the_cap_is_not_shown_as_a_replacement_glyph():
	var pane := _make_viewer()
	await get_tree().process_frame
	var cap: int = TextRead.DEFAULT_MAX_BYTES
	# cap bytes of "a" plus a 2-byte character: the read stops after its lead.
	var path := _write(_tmp.path_join("torn.txt"), "a".repeat(cap - 1) + "é")
	pane.load_file(path)
	assert_false(pane._content.contains("\uFFFD"),
		"a sequence cut by the cap must be dropped, not rendered as U+FFFD")
	assert_true(pane._content.contains("truncated"))

## Anything that is not a regular file is refused (the same gate covers
## directories, devices and FIFOs — `FileAccess.file_exists` is false for all
## of them, which is also what keeps a blocking FIFO open out of the GUI). The
## refused path stays configured so the reader can see and fix it, and the
## empty state names the folder.
func test_non_regular_path_is_refused():
	var pane := _make_viewer()
	await get_tree().process_frame
	pane.load_file(_tmp)  # a directory
	assert_eq(pane.file_path, _tmp, "the refused path stays configured for a retry")
	assert_eq(pane._content, "")
	assert_true(pane._empty.visible, "a refused read shows the failure surface")
	assert_eq(pane._empty_title.text, "Not a file")
	assert_string_contains(pane._empty_hint.text, _tmp)
	assert_true(pane._toolbar.visible, "Reload stays on screen for a retry")
	assert_false(pane._reload_button.disabled)

## A missing path is not the same as a pane that was never given one: the path
## is kept (so the layout persists it and the settings field shows it), the
## empty state says why the read failed, and Reload is live to retry.
func test_a_missing_file_explains_the_failure_and_keeps_the_path():
	var pane := _make_viewer()
	await get_tree().process_frame
	var missing := _tmp.path_join("later.txt")
	pane.load_file(missing)

	assert_eq(pane.file_path, missing, "a failed read keeps the configured path")
	assert_eq(pane._content, "")
	assert_true(pane._empty.visible, "there is nothing to show but the reason")
	assert_eq(pane._empty_title.text, "Cannot read file")
	assert_string_contains(pane._empty_hint.text, missing, "the hint names the path")
	assert_string_contains(pane._empty_hint.text, "Reload", "and the way to retry")
	assert_true(pane._toolbar.visible, "the toolbar keeps Reload reachable")
	assert_false(pane._reload_button.disabled)
	var layout := pane._get_layout_state()
	assert_eq(layout.get("file_path"), missing, "a saved layout keeps the configured path")

	_write(missing, "back\n")
	pane._reload_button.pressed.emit()

	assert_eq(pane._content, "back\n", "Reload reads the file once it is back")
	assert_false(pane._empty.visible)
	assert_true(pane._editor.visible)
	assert_eq(pane.file_path, missing)

## The row's recipe: a loaded file that disappears between reads used to clear
## both the path and the Reload affordance, leaving only the settings field.
func test_a_transient_reload_failure_keeps_the_path_and_the_retry_affordance():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _write(_tmp.path_join("flap.txt"), "before\n")
	pane.load_file(path)
	assert_eq(pane._content, "before\n")

	DirAccess.remove_absolute(path)
	pane._reload_button.pressed.emit()

	assert_eq(pane.file_path, path, "a transient failure keeps the loaded path")
	assert_eq(pane._content, "", "stale text is not shown as current")
	assert_eq(pane._editor.text, "")
	assert_true(pane._empty.visible)
	assert_string_contains(pane._empty_hint.text, path)
	assert_true(pane._toolbar.visible, "the retry affordance survives the failure")
	assert_false(pane._reload_button.disabled)

	_write(path, "after\n")
	pane._reload_button.pressed.emit()
	assert_eq(pane._content, "after\n", "Reload retries the same path")
	assert_eq(pane.file_path, path)

func test_a_relative_path_names_the_absolute_path_requirement():
	var pane := _make_viewer()
	await get_tree().process_frame
	pane.load_file("docs/notes.md")
	assert_eq(pane.file_path, "docs/notes.md", "the bad value is kept so it can be fixed")
	assert_eq(pane._empty_title.text, "Cannot read file")
	assert_string_contains(pane._empty_hint.text, "docs/notes.md")
	assert_string_contains(pane._empty_hint.text, "absolute")
	assert_true(pane._toolbar.visible)
	assert_false(pane._reload_button.disabled)

# ── Code viewer: Reload ────────────────────────────────────────────────

## Opening the same file again focuses a viewer instead of re-reading it, so
## a file changed on disk is picked up only through the explicit action.
func test_reload_re_reads_the_file_from_disk():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _write(_tmp.path_join("reload.txt"), "before\n")
	pane.load_file(path)
	assert_eq(pane._content, "before\n")
	_write(path, "after\n")
	assert_eq(pane._content, "before\n", "a load is a read, not a watch")

	pane._reload_button.pressed.emit()

	assert_eq(pane._content, "after\n", "Reload re-reads through the same gate")
	assert_eq(pane.file_path, path, "the pane still shows the same file")

func test_reload_is_disabled_when_the_pane_shows_no_file():
	var pane := _make_viewer()
	await get_tree().process_frame
	assert_true(pane._reload_button.disabled, "a fresh viewer has nothing to reload")
	pane.receive_content("some capture")
	assert_true(pane._reload_button.disabled, "a routed capture is not a file")
	assert_eq(pane.file_path, "")

## A capture replaces the document; keeping the old path would make a later
## "open this file" focus a pane that no longer shows it.
func test_a_routed_capture_drops_the_file_identity():
	var pane := _make_viewer()
	await get_tree().process_frame
	var path := _write(_tmp.path_join("before.txt"), "file\n")
	pane.load_file(path)
	pane.receive_content("capture")
	assert_eq(pane.file_path, "", "the pane no longer shows the file")

# ── File tree: in-app viewer route ─────────────────────────────────────

## A supported text file opens in-app: the tree asks its workspace for a
## `code_viewer` pane and never reaches the system handler or a confirmation.
func test_file_tree_activation_of_a_supported_file_requests_a_viewer():
	var path := _write(_tmp.path_join("note.md"), "# hi\n")
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	var requests := _requests(pane)

	_activate(pane, "note.md")

	assert_eq(requests.size(), 1, "one activation asks the workspace once")
	assert_eq(requests[0][0], "code_viewer", "Markdown is a viewer type")
	assert_eq(requests[0][1].get("file_path"), path, "the request carries the exact path")
	assert_eq(_dialogs_of(pane).size(), 0, "the in-app route never asks for confirmation")
	assert_eq(_opened, [], "the in-app route never reaches the system handler")
	assert_eq(_copied, [], "and copies nothing")

## A supported media file takes the media-pane route, like a text file takes
## the viewer route: no confirmation and no system handler.
func test_file_tree_activation_of_a_media_file_requests_the_media_pane():
	var path := _write(_tmp.path_join("clip.ogv"), "OggS — not decoded: the tree only requests a pane")
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	var requests := _requests(pane)

	_activate(pane, "clip.ogv")

	assert_eq(requests.size(), 1, "one activation asks the workspace once")
	assert_eq(requests[0][0], "media", "an Ogg video is a media type")
	assert_eq(requests[0][1].get("file_path"), path, "the request carries the exact path")
	assert_eq(_dialogs_of(pane).size(), 0, "the in-app route never asks for confirmation")
	assert_eq(_opened, [], "the in-app route never reaches the system handler")
	assert_eq(_copied, [], "and copies nothing")

## Anything the table does not name keeps the old behavior exactly: confirm,
## then hand the constructed `file://` URI to the system's default handler.
func test_file_tree_activation_of_an_unsupported_file_still_confirms():
	_write(_tmp.path_join("picture.png"), "not really a png")
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	var requests := _requests(pane)

	_activate(pane, "picture.png")

	assert_eq(requests, [], "an unsupported type must not reach a pane")
	var dialogs := _dialogs_of(pane)
	assert_eq(dialogs.size(), 1, "the system route asks first")
	if dialogs.is_empty():
		return
	assert_string_contains(AppDialog.body_of(dialogs[0]), "picture.png",
		"the confirmation must show what will be opened")
	assert_eq(_opened, [], "nothing opens before the answer")
	dialogs[0].confirmed.emit()
	assert_eq(_opened.size(), 1, "a confirmed open reaches the handler")
	assert_true(_opened[0].begins_with(pane.OPEN_SCHEME),
		"the sink constructs the URI itself")

## The one sink where the system *runs* the target rather than displaying it
## gets the same promise as every link: a handler that refuses the open copies
## the URI and says so, instead of leaving a dead press after the dialog closed.
func test_a_refused_system_open_copies_the_uri_and_warns():
	var path := _write(_tmp.path_join("picture.png"), "not really a png")
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	_open_result = ERR_CANT_OPEN
	watch_signals(ToastManager)

	_activate(pane, "picture.png")
	var dialogs := _dialogs_of(pane)
	assert_eq(dialogs.size(), 1, "the system route asks first")
	if dialogs.is_empty():
		return
	assert_eq(_copied, [], "nothing is copied before the user answers")
	dialogs[0].confirmed.emit()

	var uri: String = pane.OPEN_SCHEME + path
	assert_eq(_opened, [uri], "the confirmed open still reaches the handler")
	assert_eq(_copied, [uri], "a refusal copies the exact URI")
	assert_signal_emit_count(ToastManager, "toast_requested", 1)
	var toast_params: Array = get_signal_parameters(ToastManager, "toast_requested")
	assert_eq(toast_params.size(), 1, "the refusal raises one toast")
	if toast_params.is_empty():
		return
	var toast: Dictionary = toast_params[0]
	assert_eq(toast["level"], ToastManager.WARN, "a dead press is a warning, not a note")
	assert_string_contains(str(toast["text"]), "Couldn't open this file",
		"the sentence names the sink, not a browser")
	assert_eq(str(toast["text"]), ExternalLink.refused_file_message(uri),
		"the toast carries the file sentence for this exact URI")
	assert_eq(str(toast["source"]), "File Tree")

## A name with URI syntax in it (`#`, `%`, a space) must not make the opened
## URI resolve a different target than the path the dialog confirms.
func test_file_tree_system_open_percent_encodes_reserved_characters():
	var names := ["notes#draft.txt", "50% off.txt"]
	for file_name in names:
		var path := _write(_tmp.path_join(file_name), "x")
		var pane := _make_tree(_tmp)
		pane.open_in = "system"
		await get_tree().process_frame
		_activate(pane, file_name)
		var dialogs := _dialogs_of(pane)
		assert_eq(dialogs.size(), 1, "the system route asks first for " + file_name)
		if dialogs.is_empty():
			continue
		assert_string_contains(AppDialog.body_of(dialogs[0]), path,
			"the confirmation shows the raw path")
		dialogs[0].confirmed.emit()
		assert_eq(_opened.size(), 1, "the confirmed open reaches the handler")
		if _opened.is_empty():
			continue
		var uri: String = _opened[0]
		assert_eq(_decode_uri(uri), path,
			"the emitted URI round-trips to the exact confirmed path: " + file_name)
		assert_false(uri.contains("#") or uri.contains("?") or uri.contains(" "),
			"reserved URI syntax must be percent-encoded: " + uri)
		assert_true(uri.ends_with("/" + file_name.uri_encode()),
			"the file-name segment is percent-encoded: " + uri)
		_opened.clear()
		await get_tree().process_frame


func test_file_uri_percent_encodes_each_segment_and_keeps_the_drive():
	assert_eq(FileTreePane.file_uri("/a/notes#draft?.txt"),
		"file:///a/notes%23draft%3F.txt", "# and ? are data in the last segment")
	assert_eq(FileTreePane.file_uri("C:/Users/me/50% off.txt"),
		"file:///C:/Users/me/50%25%20off.txt",
		"the drive colon stays raw in the path, after the third slash")
	assert_eq(FileTreePane.file_uri("C:\\Users\\me\\50% off.txt"),
		"file:///C:/Users/me/50%25%20off.txt", "Windows backslashes become URI slashes")
	assert_eq(FileTreePane.file_uri("\\\\srv\\share\\50% off.txt"),
		"file://srv/share/50%25%20off.txt", "a UNC server is the authority, not a double slash")

## The per-tree setting can keep every file on the system path, including the
## types the viewer supports.
func test_open_in_system_keeps_the_confirmation_for_a_supported_file():
	_write(_tmp.path_join("note.md"), "# hi\n")
	var pane := _make_tree(_tmp)
	pane.open_in = "system"
	await get_tree().process_frame
	var requests := _requests(pane)

	_activate(pane, "note.md")

	assert_eq(requests, [], "system mode must not request a pane")
	assert_eq(_dialogs_of(pane).size(), 1,
		"even a supported file gets the system confirmation in this mode")

## A non-absolute path never becomes a pane request either — the same guard
## the system path applies (`_confirm_open`, covered below).
func test_file_tree_refuses_a_non_absolute_viewer_open():
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	var requests := _requests(pane)
	pane._open_activated("relative/note.md")
	assert_eq(requests, [], "a relative path must not reach the workspace")
	assert_eq(_dialogs_of(pane).size(), 0)

func test_file_tree_directory_activation_expands_without_a_dialog():
	DirAccess.make_dir_recursive_absolute(_tmp.path_join("sub"))
	_write(_tmp.path_join("sub/inner.txt"), "x")
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	var item := _item_named(pane._tree, "sub")
	assert_not_null(item, "the tree must list the directory")
	item.select(0)
	pane._tree.emit_signal("item_activated")

	assert_eq(_dialogs_of(pane).size(), 0, "expanding a directory is not an open")
	assert_gt(item.get_child_count(), 0, "the directory must lazily list its children")

func test_file_tree_refuses_a_non_absolute_path():
	var pane := _make_tree(_tmp)
	await get_tree().process_frame
	pane._confirm_open("relative/note.md")
	assert_eq(_dialogs_of(pane).size(), 0, "a non-absolute path must not reach the handler")

## Past the read cap the text view carries the notice after the text; the
## rendered view has to show it above the body instead, because a notice
## appended to a source at the renderer's cap is the first thing the cut drops
## — which is exactly the size this notice exists for.
func test_a_markdown_file_past_the_cap_announces_the_cut_in_the_rendered_view():
	var pane := _make_viewer()
	await get_tree().process_frame
	var cap: int = TextRead.DEFAULT_MAX_BYTES
	var path := _write(_tmp.path_join("huge.md"), "# Head\n\n" + "a".repeat(cap))
	pane.load_file(path)

	assert_true(pane._markdown.visible, "a .md file renders by default")
	var shown: String = pane._markdown.get_parsed_text()
	assert_true(shown.begins_with("… truncated"), "the notice belongs above the body")
	assert_string_contains(shown, "Head", "and the head of the file is still rendered")
	# The source the renderer parsed carries no notice of its own — the pane
	# shows one line, not the notice twice (once as a paragraph at the end).
	assert_true(pane._source.begins_with("# Head"))
	assert_false(pane._source.contains("truncated"))
	assert_eq(pane._notice, TextRead.truncation_notice(cap, cap + 8))
	assert_string_contains(pane._content, "truncated",
		"the text view still says so at the end of the text it holds")
