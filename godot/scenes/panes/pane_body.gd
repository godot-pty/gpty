class_name PaneBody
extends Control
# Base class for all pane types — shared infrastructure for settings,
# serialization, and the pane settings panel.

signal title_changed(new_title: String)

## Panes never spawn panes. A body that needs another pane asks its workspace
## by emitting this; the workspace is the only spawner, attaches the new pane
## through its usual path and activates it. `settings` is the same dictionary
## `TerminalManager.spawn_pane`/`apply_settings` consume (`type` plus the
## pane's own keys, e.g. `{"file_path": ...}` for a code viewer). The
## workspace may answer with an existing pane instead of a new one (a viewer
## already showing that file is focused), so a body must not assume its
## request created anything.
signal request_pane(type: String, settings: Dictionary)

@export var pane_name := "":
	set(value):
		pane_name = value
		refresh_accessibility_name()
## Stable logical link used by profiles and companion panes. Unlike
## `pane_label`, this value survives save/restore.
@export var attachment_id := ""
## True only while the workspace is moving this pane to another grid. A move
## is not a close, but re-parenting the wrapper fires `_exit_tree`; the pane
## types that stop a backend there must leave it running. Set around the
## reparent and cleared immediately after (`WorkspacePaneLifecycle.move_panes_into`).
var backend_preserved := false
## Broadcast-targeting tags; each sanitized like attachment_id.
@export var tags: Array = []
@export var font_size: int = 14:
	set(value):
		# The settings panel re-sends the whole gathered dict on every
		# keystroke; a repeated size must not re-measure or repaint.
		if value == font_size:
			return
		font_size = value
		_recompute_cell_metrics()

## The workspace this pane was attached to (its `ws-<12 hex>` id), the pane's
## own directory override from `PaneCwdStore`, and the workspace's directory.
## All three are written by `Workspace` — never by a file, never over IPC — and
## only panes that spawn a child read the pair (`spawn_cwd`).
var workspace_id := ""
var pane_cwd := ""
var workspace_cwd := ""


## "T1", "C3", etc. Assigned by TerminalManager. The pane's accessible name is
## derived from it, so every assignment refreshes the identity.
var pane_label: String = "":
	set(value):
		pane_label = value
		refresh_accessibility_name()

func _ready():
	add_to_group("panes")
	refresh_accessibility_name()


## The name a surface shows for this pane: the user's own name for it, else its
## type's display name. Never the shell's title: that is program-controlled
## text and stays on the pane, not in the app's own chrome.
func display_name() -> String:
	if pane_name != "":
		return pane_name
	var type_name := _default_title()
	var info: Variant = PaneTypes.ALL.get(_pane_type())
	if info is Dictionary:
		type_name = str(info.get("name", type_name))
	return type_name

## The pane's accessible identity: its label plus the type (or the user's own
## name for it). A screen reader meets a pane as one named region before it
## reads the body, so the name has to say both which pane and what kind.
func refresh_accessibility_name() -> void:
	var display := display_name()
	accessibility_name = ("%s: %s" % [pane_label, display]) if pane_label != "" else display

## The inset every pane's content keeps from the pane's own edge.
##
## The tile wrapper adds a 1 px border and `BodyVBox` adds no separation, so a
## pane that laid its root out at the full rect printed its first line on the
## border. Six pixels is a token step: enough to separate text from the frame,
## little enough for a 180 px tile.
const CONTENT_INSET := UiTokens.SPACE_MD

## Lay `node` out as this pane's content frame: the full rect, inset by
## `CONTENT_INSET` on every side. One definition, because five panes were each
## about to spell the same four offsets. A pane whose surface is its own pixels
## edge to edge (a terminal's grid, a video's frame) does not call it.
func _fill_content(node: Control) -> void:
	node.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	node.offset_left += CONTENT_INSET
	node.offset_top += CONTENT_INSET
	node.offset_right -= CONTENT_INSET
	node.offset_bottom -= CONTENT_INSET

## The one "nothing to show yet" surface: a centred hero glyph, a title and a
## sentence that names the fix, laid over `content`.
##
## The media pane's placeholder was this shape inline while the code viewer had
## only a disabled Reload button, so one pane explained itself and the other did
## not. `title` and `hint` may be empty when the pane owns its wording (media
## rewrites both from `_show_idle`/`_show_error`). The wiki pane keeps its single
## centred sentence: its toolbar stays live above it and every message it shows
## is a one-line diagnostic, not a state.
##
## Returns `{host, title, hint}` so the pane keeps the refs it needs to rewrite
## the text without rebuilding the surface. The host is an arrival: it fades in
## through `UiMotion.arrive` (a 4 px rise at Full), once, when the pane builds
## it. A caller that builds before the content is in the tree gets the final
## frame, never a surface frozen at alpha 0.
static func empty_state(content: Control, glyph: String, title: String, hint: String, font_px: int) -> Dictionary:
	var host := CenterContainer.new()
	content.add_child(host)
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var box := VBoxContainer.new()
	box.name = "EmptyBox"
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", UiTokens.SPACE_LG)
	host.add_child(box)

	var glyph_label := Label.new()
	glyph_label.name = "EmptyGlyph"
	glyph_label.text = glyph
	glyph_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	glyph_label.add_theme_font_size_override("font_size", UiTokens.FS_HERO)
	box.add_child(glyph_label)

	# A title can carry file-supplied text (a media file's name): one line that
	# ellipsizes inside a fixed width, so it cannot stretch the pane's minimum
	# width to the length of a 120-character name.
	var title_label := Label.new()
	title_label.name = "EmptyTitle"
	title_label.text = title
	title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_label.clip_text = true
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_label.custom_minimum_size.x = 200
	box.add_child(title_label)

	var hint_label := Label.new()
	hint_label.name = "EmptyHint"
	hint_label.text = hint
	hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_label.custom_minimum_size.x = 200
	box.add_child(hint_label)

	empty_state_font(title_label, hint_label, font_px)
	UiMotion.arrive(host, UiMotion.ARRIVAL_MS, UiMotion.ARRIVAL_RISE_PX)

	return {"host": host, "title": title_label, "hint": hint_label}

## Capture only: freeze `surface`'s arrival at `progress` (0-1). The `-s`
## harness cannot name `UiMotion` (it names the SettingsManager autoload), so it
## calls this on the body, the way it calls `pin_effects`.
func pin_arrival_at(surface: Control, progress: float) -> void:
	UiMotion.pin_arrival(surface, progress)

## Re-apply `font_px` to an empty-state surface's two text lines: the title is
## one step above the body text, so both move together.
static func empty_state_font(title: Label, hint: Label, font_px: int) -> void:
	if title:
		title.add_theme_font_size_override("font_size", font_px + 2)
	if hint:
		hint.add_theme_font_size_override("font_size", font_px)

## One row of a pane's own settings card: a label in the shared column and the
## control filling the rest.
##
## Every pane type used to carry its own four-line copy of this (file tree, CLI
## view, code viewer, media, wiki, inspector), so a card's label column differed
## per pane and the row each one built was free to disagree with the Settings
## card's. The builder is `UiWidgets.setting_field`, and the pane card is 380 px
## wide, so every field there is a wide one (one per line).
##
## Returns the row: the inspector reads it to place a command hint.
func _add_setting_row(parent: Container, label: String, control: Control) -> HBoxContainer:
	var row := UiWidgets.setting_field(label, control, true)
	parent.add_child(row)
	# The immediate fit keeps a card that is never laid out usable; the deferred
	# one measures with the real theme once the panel's content enters the tree.
	UiWidgets.fit_label_column(UiWidgets.setting_rows(parent))
	_fit_setting_rows.call_deferred(parent.get_instance_id())
	return row

## Re-measure the card's shared label column after every row is built and the
## content has inherited the app theme. One deferred call per add is cheap: the
## last one sees the complete row list. The id is passed rather than the node:
## a deferred argument that has been freed cannot be converted, while a freed
## id resolves to null here.
func _fit_setting_rows(parent_id: int) -> void:
	var parent := instance_from_id(parent_id) as Container
	if parent == null or not is_instance_valid(parent):
		return
	UiWidgets.fit_label_column(UiWidgets.setting_rows(parent))

## Re-apply the pane's text size to the views this type owns.
##
## Called by the `font_size` setter for every pane type, and by a type at the
## end of its own setup. An override must tolerate being called before its
## widgets exist (a spawn applies the saved settings before `_ready` runs),
## re-apply the size to every view the type owns, and invalidate any height it
## measured at the old font.
func _recompute_cell_metrics():
	pass  # overridden by every type that renders text

## Apply a settings dictionary to this pane.
##
## Every key goes through `PaneTypes.settings_schema(_pane_type())`: the closed
## per-type table is the only way a value reaches a property. Files are already
## filtered at their boundary (`PaneTypes.sanitize_tile`); this second gate is
## what stops a programmatic caller - or a future path that forgets to sanitize
## - from setting an arbitrary exported property (the hole that let a layout
## choose `font_bold_path` and have it `load()`ed). A key outside the table is
## ignored, never assigned.
func apply_settings(settings: Dictionary):
	var accepted: Dictionary = PaneTypes.sanitize_settings(
		_pane_type(), settings, PaneTypes.SOURCE_RUNTIME)["settings"]
	for key in accepted:
		var v = accepted[key]
		match key:
			"type":
				pass  # the discriminator; `_pane_type()` is a method, not a property
			"pane_name":
				pane_name = v
			"font_size":
				font_size = v
			"tags":
				tags = v
			_:
				# Keys a pane applies itself (`graph`, `loop`, `open_note`) have
				# no property of this name: its own `apply_settings` reads them
				# from the same dictionary.
				if key in self:
					set(key, v)
	ensure_attachment_id()
	if accepted.has("pane_name"):
		title_changed.emit(pane_name if pane_name != "" else _default_title())

## The global render cap's pane-side default; a pane with its own cap keeps it.
func set_global_max_fps(_value: int) -> void:
	pass  # overridden by TerminalPane; other pane types have no grid cadence

## Apply the user's own per-pane state, after the saved settings at attach.
##
## Some pane settings are the user's gestures rather than file content — the
## Inspector's prompt and auto-send switches (`PaneInspectorStore`, keyed by
## `attachment_id`) — so they live in a user-owned store that a layout or
## profile cannot write, and the pane reads them here, once the id is final.
## The base reads the pane's own directory from `PaneCwdStore`; a pane with
## more user-owned state overrides this and calls `super`.
## `WorkspacePaneLifecycle.attach_pane_into` is the only caller, so every entry route
## (spawn, restore, type swap) applies it.
func apply_user_state():
	# Keyed by (workspace, pane): `Workspace` sets `workspace_id` just before
	# this call. A pane attached outside a workspace has no id and no entry.
	pane_cwd = PaneCwdStore.dir_for(workspace_id, attachment_id)

## The directory this pane's child starts in: its own override when usable,
## else the workspace's, else the user's home (else "" when no home is known,
## and the child inherits gpty's own directory).
##
## Both spawn paths - a terminal's PTY and a `cli_view`'s child - read this one
## answer, so they cannot start in different places when no directory is
## configured. Resolved at the moment of the spawn rather than cached, so a
## `cli_view` Restart re-checks a path that may have been unmounted since.
func spawn_cwd() -> String:
	return PaneCwdStore.resolve(workspace_id, attachment_id, pane_cwd, workspace_cwd)

## The Directory block Pane Settings shows on panes that spawn a child: the
## pane's own directory (a picker), the action that clears it back to the
## workspace's, and the value it inherits while empty. The current value lives
## in the returned node's `path` meta; the caller's gather func reads it as
## `pane_cwd`.
##
## One builder for the terminal and the CLI view: two copies of a picker plus a
## clear action would drift, and the inherited line has to name what
## `spawn_cwd` actually falls back to.
func _build_pane_dir_row(panel: Control) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.name = "PaneDirectoryBlock"
	box.add_theme_constant_override("separation", UiTokens.SPACE_XS)

	var title := Label.new()
	title.text = "Directory:"
	box.add_child(title)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	box.add_child(row)

	var inherited := workspace_cwd
	if inherited == "":
		inherited = PaneCwdStore.home_dir()
	if inherited == "":
		inherited = "gpty's own directory"
	var value_btn := UiWidgets.button()
	value_btn.name = "PaneDirectory"
	value_btn.clip_text = true
	value_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	value_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	value_btn.tooltip_text = "This pane's own directory at its next start"
	row.add_child(value_btn)

	var clear_btn := UiWidgets.button("Use workspace directory")
	clear_btn.tooltip_text = "Clear this pane's directory and inherit %s" % inherited
	row.add_child(clear_btn)

	# One writer for the row's own state, so the button text, the clear
	# action's enabled state and the gathered value cannot disagree.
	var show := func(path: String):
		box.set_meta("path", path)
		value_btn.text = path if path != "" else "Inherits %s" % inherited
		clear_btn.disabled = path == ""
	show.call(PaneCwdStore.dir_for(workspace_id, attachment_id))

	value_btn.pressed.connect(func():
		var dlg := AppDialog.picker(panel, "Directory for this pane", FileDialog.FILE_MODE_OPEN_DIR)
		var start: String = str(box.get_meta("path", ""))
		if start != "" and DirAccess.dir_exists_absolute(start):
			dlg.current_dir = start
		dlg.dir_selected.connect(func(dir: String):
			show.call(dir)
			panel._debounce_timer.start()
			dlg.queue_free())
		dlg.canceled.connect(dlg.queue_free)
		AppDialog.popup(dlg, 0.6))
	clear_btn.pressed.connect(func():
		show.call("")
		panel._debounce_timer.start())

	var caption := Label.new()
	caption.text = "Applies to this pane's next start — the program already running here does not move."
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	caption.theme_type_variation = UiTheme.MUTED_LABEL
	box.add_child(caption)
	return box

## Every pane has a stable public id. Generate one when no saved
## attachment_id was applied (fresh panes, legacy wrappers).
func ensure_attachment_id():
	if attachment_id == "":
		attachment_id = PaneTypes.generate_attachment_id()

func _default_title() -> String:
	return get_class()

func _get_layout_state() -> Dictionary:
	return {
		"type": _pane_type(),
		"pane_name": pane_name,
		"attachment_id": attachment_id,
		"tags": tags.duplicate(),
		"font_size": font_size,
	}

func _pane_type() -> String:
	return "base"  # overridden by concrete types

## The control that takes the keyboard when this pane is entered from outside:
## pane chrome's Escape, or a chrome action that leaves the pane on screen
## (`TerminalManager._return_focus_to_body`). Null means the pane has no aim of
## its own and the caller falls back to `KeyboardFocus.first_reachable`, the
## pane's first tab stop.
##
## A terminal is its own grid. A wiki pane showing a note aims at the buffer,
## because that is where a keyboard user continues and the toolbar is one chord
## away from it; the pane's first tab stop would be Back, a top-row action the
## note view does not need as an entry.
func keyboard_entry() -> Control:
	return null

## The pane's own action bar - a view pane's Reload / Restart row - when it has
## one. It is a keyboard ring (`KeyboardFocus.ring`) and Escape leaves it for
## `keyboard_entry`. Null on a pane whose actions live in its title bar.
var _action_bar: Control = null

## Move the keyboard into the action bar's first stop. False when the pane has
## no bar on screen or it offers no stop (an empty viewer hides its toolbar, and
## a stopped CLI view disables both buttons).
func focus_toolbar() -> bool:
	if _action_bar == null or not _action_bar.is_visible_in_tree():
		return false
	var first := KeyboardFocus.first_reachable(_action_bar)
	if first == null:
		return false
	first.grab_focus()
	return true

## Whether `owner` is one of this pane's action-bar controls - the scope test
## the shared Escape ladder uses, so an inactive pane never reacts.
func toolbar_has_focus(owner: Control) -> bool:
	return _action_bar != null and owner != null and _action_bar.is_ancestor_of(owner)

## Escape from the action bar goes one level out, to the control the pane is
## entered through (`keyboard_entry`). A pane with nothing to return to releases
## the keyboard rather than leaving it on a button, and never falls back into the
## bar itself - that would make Escape a no-op inside the one ring it owns.
func leave_toolbar() -> void:
	var back := keyboard_entry()
	if back != null and (not back.is_visible_in_tree() \
			or (_action_bar != null and _action_bar.is_ancestor_of(back))):
		back = null
	if back != null:
		back.grab_focus()
		return
	var owner := get_viewport().gui_get_focus_owner()
	if owner != null:
		owner.release_focus()

## Status primitives for `paneStatus`, or null when the pane has none.
##
## A terminal returns its process/grid document; the media pane returns its
## transport state. The IPC aggregate lists a pane with `status: null` rather
## than dropping it, so a client can still see that the pane exists.
func status_document() -> Variant:
	return null

## The grid has given this pane's tile the rect it is drawn at, on every layout
## pass (`WorkspaceLayoutCoordinator.apply_layout`). A pane that must know its drawn size — a
## terminal spawns its child at it — waits for this, because a tile the grid has
## never positioned is only as big as the container's minimum. The default panes
## read their size from Godot's layout and do not need it.
func mark_tile_laid_out() -> void:
	pass

## Routed-content capability contract.
##
## Routers must ask before delivery, and acknowledge source data only when
## receive_content() returns true. Receivers may decline because of their
## role, state, or a runtime failure; routers should then try the next match.
func can_receive_content(_event: Dictionary = {}) -> bool:
	return false

func receive_content(_text: String, _event: Dictionary = {}) -> bool:
	return false

## Agent-state observation contract.
##
## A pane observes ONE terminal, named by its stable `attachment_id`; a
## terminal observes itself (it returns its own id, because the tiered tracker
## it reads is that terminal's state). Empty means the pane observes nothing —
## the base default.
##
## `on_agent_state_changed` is called with that terminal's state on every
## change, and once when the pane enters a workspace (or when the observed
## terminal attaches after it — restore order is not fixed), so a companion
## created mid-session starts informed instead of waiting for the next
## transition. States are `idle` / `working` / `needs-attention` /
## `completed` / `failed`.
##
## DISPLAY ONLY. A Tier 2 declaration is spoofable by anything that prints to
## the terminal, and Tier 3 is a heuristic; a hook must never feed a decision,
## an action, a capture, or IPC. The titlebar badge has always followed that
## rule, and it is this contract's first implementation.
func agent_state_source_id() -> String:
	return ""

func on_agent_state_changed(_state: String) -> void:
	pass

## Close contract: ask before this pane is destroyed.
##
## `answer` receives whether the pane may go — `true` proceeds with the
## teardown, `false` cancels it and the pane stays exactly as it is. The
## answer may be deferred (a pane with unsaved work opens a Save/Discard
## dialog), so a caller must never assume it lands before `request_close`
## returns, and it must never destroy the pane itself: whoever asks passes a
## continuation as `answer`. The base answers `true` immediately — a pane with
## nothing to lose never asks — and every destruction path goes through here:
## the workspace's kill, swap, reset, workspace-close and layout-reload paths,
## and quitting the app.
func request_close(answer: Callable) -> void:
	answer.call(true)

## The state half of the close contract: whether this pane holds work that a
## close would destroy. A caller that cannot show a dialog — an IPC client,
## which has no way to answer one — checks this and refuses instead of asking
## (the same rule `profileLoad` applies to an untrusted profile).
func has_unsaved_state() -> bool:
	return false

## Whether applying `settings` would discard work this pane holds unsaved.
##
## The save/discard question belongs to the user, so a caller that cannot answer
## it (an IPC verb) refuses instead of asking. A pane whose settings never touch
## its document answers false, which is every pane but the wiki's vault change.
func would_discard_unsaved(_settings: Dictionary) -> bool:
	return false

## Whether destroying this pane would stop work that is still running — the
## other thing a close can lose, and a different question from unsaved state:
## a process can be restarted, a lost edit cannot. A caller that can show a
## dialog aggregates this across the panes an action destroys and asks once
## (the workspace's `_ask_running_then`); a caller that cannot (IPC) treats
## the action itself as consent and proceeds.
func has_running_work() -> bool:
	return false

# Override to add type-specific settings controls.
# `panel` provides `_debounce_timer` and `_gather_func` (set by each type).
func _build_pane_settings_ui(_panel: Control) -> Control:
	return VBoxContainer.new()
