extends PaneBody
class_name CodeViewerPane
# Simple read-only code viewer with syntax highlighting.

@export var file_path := ""
@export var language := ""
## auto | source | rendered
@export var view_mode := "auto"

var _editor: CodeEdit
var _markdown: MarkdownView
var _view_toggle: Button
var _reload_button: Button
var _toolbar: HBoxContainer
## The "nothing to show" surface the pane shows while it has neither a file nor
## routed content, and its two text lines (kept so a font change reaches them).
var _empty: Control
var _empty_title: Label
var _empty_hint: Label
## The editor's text: the read plus its notice when the read hit the cap.
var _content := ""
## What the rendered view gets: the read itself, with no notice in it — a
## source at the renderer's cap is exactly where an appended notice would be
## cut — and the notice it shows above the body instead.
var _source := ""
## The source the rendered view last displayed. A settings refresh (rename,
## font size, language) re-enters `_refresh_view` with the same source, and
## only a new document should send the rendered view back to line 0 — so every
## document replacement (`load_file`, `receive_content`, `_clear_content`)
## clears this: equal text alone cannot tell a new document from a refresh.
var _rendered_source := ""
var _notice := ""
## Why the last read failed, as `{title, hint}` for the empty state; `{}` when
## nothing failed (the pane is unset or holds a document).
var _problem := {}
var _show_rendered := false
## The two scroll chevrons over the body, rebound to whichever view is shown.
var _scroll_hints: ScrollHints

func _ready():
	super._ready()

	var root = VBoxContainer.new()
	_fill_content(root)
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(root)

	_toolbar = HBoxContainer.new()
	_toolbar.name = "Toolbar"
	root.add_child(_toolbar)
	_action_bar = _toolbar

	# Opening the same file again focuses this pane instead of re-reading it
	# (a viewer's scroll, selection and mode belong to its document), so a
	# file changed on disk is refreshed by this explicit action.
	_reload_button = UiWidgets.button("Reload")
	_reload_button.name = "ReloadButton"
	_reload_button.tooltip_text = "Re-read this file from disk"
	_reload_button.pressed.connect(reload)
	_toolbar.add_child(_reload_button)

	_view_toggle = UiWidgets.button("")
	_view_toggle.name = "ViewToggle"
	_view_toggle.pressed.connect(_toggle_view)
	_toolbar.add_child(_view_toggle)

	var content_root = Control.new()
	content_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(content_root)

	_editor = CodeEdit.new()
	_editor.name = "CodeEdit"
	_editor.editable = false
	_editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_editor.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_root.add_child(_editor)
	_editor.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_markdown = MarkdownView.new()
	_markdown.name = "MarkdownView"
	_markdown.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_markdown.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_root.add_child(_markdown)
	_markdown.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	# The two scroll chevrons, over the body below the toolbar. The region is
	# `content_root`, which both views fill, so their corner is the same in
	# source and rendered mode; `_refresh_view` rebinds the bar.
	_scroll_hints = ScrollHints.attach(self, content_root)

	# A pane with no file used to be a blank editor under a disabled Reload: no
	# text, no explanation, no route to a file. It now says what it is and the
	# two ways out (the File Tree, or the pane's own settings), on the same
	# surface the media pane shows.
	var unset := no_file_problem()
	var empty := PaneBody.empty_state(
		content_root,
		str(PaneTypes.ALL.get("code_viewer", {}).get("icon", "{}")),
		str(unset["title"]),
		str(unset["hint"]),
		font_size)
	_empty = empty["host"] as Control
	_empty.name = "EmptyState"
	_empty_title = empty["title"] as Label
	_empty_hint = empty["hint"] as Label
	# One owner for every text view's size: this call sizes the editor, the
	# rendered view and the empty surface from the same `font_size`.
	_recompute_cell_metrics()

	if file_path != "":
		load_file(file_path)
	else:
		_refresh_view()

func load_file(path: String):
	# The read guard (regular-file gate, 1 MiB cap, torn-UTF8-safe decode)
	# lives in TextRead so the wiki pane reads a note under the same rules.
	file_path = path
	if path == "":
		_problem = {}
		_clear_content()
		return
	var r := TextRead.read_prefix(path)
	if not r.ok:
		var reason := str(r.get("reason", ""))
		_problem = read_problem(path, reason)
		# The empty state carries the reason to the reader; a debug build also
		# echoes the path and reason (never the file's bytes) for a bug report.
		if OS.is_debug_build():
			print("[CodeViewerPane] cannot read %s (%s)" % [path, reason])
		# Keep `file_path` and `_problem`: the pane still points at the file, so
		# the layout persists it, pane settings shows it, and Reload can retry.
		_clear_content()
		return
	_problem = {}
	_source = r.text
	_rendered_source = ""
	_notice = (
		TextRead.truncation_notice(TextRead.DEFAULT_MAX_BYTES, r.size) if r.truncated else ""
	)
	# The text view carries the notice as text (it is a pane of the file's
	# bytes, and the end of the text is where a reader gets to); the rendered
	# view shows it above the body, so the source it parses is the bare read.
	_content = _source if _notice == "" else _source + "\n\n" + _notice + "\n"
	_editor.text = _content

	# Basic syntax detection from extension. `add_comment_string` never
	# existed on Godot 4's CodeEdit: the call raised a script error and
	# aborted `load_file` before `_refresh_view()` for every extension it
	# matched, so the pane stayed on the previous file's view.
	_editor.clear_comment_delimiters()
	var ext = path.get_extension().to_lower()
	match ext:
		"gd", "py":
			_editor.add_comment_delimiter("#", "", true)
		"rs", "c", "cpp", "h", "hpp":
			_editor.add_comment_delimiter("//", "", true)
	_refresh_view()

## Entering this pane from its title bar lands in the text, not on Reload: the
## `first_reachable` fallback would now pick the toolbar's first button.
func keyboard_entry() -> Control:
	if _editor != null and _editor.is_visible_in_tree():
		return _editor
	if _markdown != null and _markdown.is_visible_in_tree() \
			and _markdown.focus_mode != Control.FOCUS_NONE:
		return _markdown
	return null

## Re-read the file being shown. `load_file` is the same gate a first open
## uses (regular file, 1 MiB cap, torn-tail drop), so a file that is gone or
## became non-regular clears the pane rather than showing stale text as if it
## were current.
func reload():
	if file_path == "":
		return
	var scroll := _editor.scroll_vertical
	var caret := _editor.get_caret_line()
	load_file(file_path)
	if _editor.text != "":
		_editor.set_caret_line(mini(caret, _editor.get_line_count() - 1))
		_editor.scroll_vertical = scroll

## Clear the document without touching `file_path`: a failed read keeps the
## configured path (persisted in the layout, shown in pane settings) so Reload
## can retry it; the caller sets `_problem` before this refreshes the view.
func _clear_content():
	_content = ""
	_source = ""
	_rendered_source = ""
	_notice = ""
	if _editor != null:
		_editor.text = ""
	_refresh_view()

## The empty-state wording when the pane has no file configured at all.
static func no_file_problem() -> Dictionary:
	return {
		"title": "No file open",
		"hint": "Open a file from the File Tree, or set a path in pane settings.",
	}

## The empty-state wording for a failed read: the reason `TextRead` gave, the
## path that failed, and the fix. A missing file and a non-regular one (FIFO,
## device) share `TextRead`'s regular-file gate, so the hint names both.
static func read_problem(path: String, reason: String) -> Dictionary:
	match reason:
		TextRead.FAILURE_EMPTY:
			return no_file_problem()
		TextRead.FAILURE_NOT_ABSOLUTE:
			return {
				"title": "Cannot read file",
				"hint": "Not an absolute file path: %s — set one in pane settings." % path,
			}
		TextRead.FAILURE_DIRECTORY:
			return {
				"title": "Not a file",
				"hint": "%s is a folder — choose a file in pane settings." % path,
			}
		TextRead.FAILURE_MISSING:
			return {
				"title": "Cannot read file",
				"hint": "%s does not exist or is not a regular file — fix the path in pane settings, or press Reload once it is back." % path,
			}
		TextRead.FAILURE_BAD_SIZE:
			return {
				"title": "Cannot read file",
				"hint": "Could not determine the size of %s — press Reload to try again." % path,
			}
		TextRead.FAILURE_OPEN:
			return {
				"title": "Cannot read file",
				"hint": "%s could not be opened — check its permissions, then press Reload." % path,
			}
		_:
			return {
				"title": "Cannot read file",
				"hint": "Could not read %s — check the path in pane settings, then press Reload." % path,
			}

func _is_markdown() -> bool:
	var effective = language.to_lower()
	if effective == "":
		effective = file_path.get_extension().to_lower()
	return effective == "md" or effective == "markdown"

func _refresh_view():
	if _editor == null or _markdown == null or _view_toggle == null or _empty == null:
		return
	# A routed capture is content without a file (`receive_content` clears
	# `file_path` on purpose), a failed read keeps its path with no document
	# (`_problem` set), and a read that succeeded can still hold zero bytes
	# (or only a torn UTF-8 tail that decoded to nothing). So the empty
	# surface is for "no file configured" or "the read failed": a loaded
	# empty document is still a document, shown as a blank editor.
	var has_content := _content != ""
	var has_file := file_path != ""
	var has_document := has_content or (has_file and _problem.is_empty())
	var empty := not has_document
	var can_render = _is_markdown()
	_show_rendered = has_content and can_render and view_mode != "source"
	# An unset pane shows its own state and no toolbar: a disabled Reload over a
	# blank editor was the whole empty state before, and it explains nothing.
	# A pane holding a file keeps its toolbar even when the read failed, so
	# Reload stays an affordance to retry a transient failure.
	_toolbar.visible = has_content or has_file
	_empty.visible = empty
	if empty:
		var problem: Dictionary = _problem if not _problem.is_empty() else no_file_problem()
		_empty_title.text = str(problem.get("title", ""))
		_empty_hint.text = str(problem.get("hint", ""))
	_editor.visible = has_document and not _show_rendered
	_markdown.visible = has_content and _show_rendered
	_reload_button.disabled = not has_file
	_view_toggle.visible = has_content and can_render
	_view_toggle.text = "View source" if _show_rendered else "Render Markdown"
	if _show_rendered:
		_markdown.set_source_notice(_notice)
		_markdown.render_now(_source)
		if _source != _rendered_source:
			_rendered_source = _source
			_markdown.scroll_to_line(0)
	# The ring names only the buttons on screen: the view toggle is hidden for
	# anything that is not Markdown, and a one-member ring is a stop with no wrap.
	KeyboardFocus.ring(KeyboardFocus.reachable_children(_toolbar))
	# The chevrons drive whichever body is in front; an empty pane binds a
	# hidden view's empty bar, which shows neither.
	_scroll_hints.bind_bar((_markdown if _show_rendered else _editor).get_v_scroll_bar())

func _toggle_view():
	if not _is_markdown():
		return
	view_mode = "source" if _show_rendered else "rendered"
	_refresh_view()

## Receive text content from concept routing (e.g., captured command output).
## Replaces the editor content and scrolls to the top.
func can_receive_content(_event: Dictionary = {}) -> bool:
	return _editor != null

func receive_content(text: String, _event: Dictionary = {}) -> bool:
	if not can_receive_content(_event):
		return false
	_content = text
	# A routed capture is the whole text — nothing was cut before the pane got
	# it — so the only cut a reader can be missing is the renderer's own, which
	# the view reports from its answer.
	_source = text
	_rendered_source = ""
	_notice = ""
	_problem = {}
	# The pane now shows the capture, not a file. Keeping `file_path` would
	# make a later "open this file" focus a viewer that no longer shows it,
	# and would save the path into the layout as if the pane still held it.
	file_path = ""
	_editor.text = text
	_editor.set_caret_line(0)
	_refresh_view()
	return true

func _recompute_cell_metrics():
	if _editor:
		_editor.add_theme_font_size_override("font_size", font_size)
	if _markdown:
		_markdown.add_theme_font_size_override("normal_font_size", font_size)
		_markdown.add_theme_font_size_override("mono_font_size", font_size)
	PaneBody.empty_state_font(_empty_title, _empty_hint, font_size)

func _pane_type() -> String:
	return "code_viewer"

func _get_layout_state() -> Dictionary:
	var state = super._get_layout_state()
	state.merge({"file_path": file_path, "language": language, "view_mode": view_mode})
	return state

func apply_settings(settings: Dictionary):
	# The panel re-applies the whole gathered dict on every debounced edit, so
	# a name or font change arrives with the same `file_path`. Reloading then
	# would re-read the document and reset the read-only editor's caret and
	# scroll for an unrelated edit; only a path that actually moved reloads.
	var previous_path := file_path
	super.apply_settings(settings)
	if settings.get("file_path") is String and _editor != null:
		if file_path != previous_path:
			load_file(file_path)
		elif is_inside_tree():
			_refresh_view()
	elif is_inside_tree():
		_refresh_view()

func _build_pane_settings_ui(panel: Control) -> Control:
	var v = VBoxContainer.new()
	v.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	
	# ── Shared pane controls ──
	var name_le = UiWidgets.text_field(pane_name, "Code Viewer")
	name_le.text_changed.connect(func(_s): panel._debounce_timer.start())
	_add_setting_row(v, "Name:", name_le)
	
	var font_spin = UiWidgets.number_field(font_size, 8, 32)
	font_spin.value_changed.connect(func(_v): panel._debounce_timer.start())
	_add_setting_row(v, "Font size:", font_spin)
	
	v.add_child(HSeparator.new())
	
	# ── Code viewer controls ──
	var file_le = UiWidgets.text_field(file_path, "/path/to/file")
	file_le.text_changed.connect(func(_s): panel._debounce_timer.start())
	_add_setting_row(v, "File:", file_le)
	
	var lang_opt = UiWidgets.option()
	for lang in PaneTypes.CODE_VIEWER_LANGUAGES:
		lang_opt.add_item(lang if lang != "" else "(auto)")
	var sel = maxi(0, PaneTypes.CODE_VIEWER_LANGUAGES.find(language))
	lang_opt.selected = sel
	lang_opt.item_selected.connect(func(_idx): panel._debounce_timer.start())
	_add_setting_row(v, "Language:", lang_opt)

	var view_labels := PackedStringArray()
	for mode in PaneTypes.CODE_VIEWER_VIEW_MODES:
		view_labels.append(str(mode).capitalize())
	var view_opt := UiWidgets.radio_group(view_labels,
			maxi(0, PaneTypes.CODE_VIEWER_VIEW_MODES.find(view_mode)),
			func(_idx): panel._debounce_timer.start())
	_add_setting_row(v, "View:", view_opt)

	panel._gather_func = func():
		var view_idx := UiWidgets.radio_index(view_opt)
		return {
			"pane_name": name_le.text.strip_edges(),
			"font_size": int(font_spin.value),
			"file_path": file_le.text.strip_edges(),
			"language": PaneTypes.CODE_VIEWER_LANGUAGES[lang_opt.selected] if lang_opt.selected >= 0 else "",
			"view_mode": PaneTypes.CODE_VIEWER_VIEW_MODES[view_idx] if view_idx >= 0 else "auto",
		}
	
	return v
