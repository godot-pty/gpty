extends GutTest
# Reasoning pane — passive agent-event projection; never owns jobs or captures.

var _pane

func before_each():
	_pane = ReasoningPane.new()
	_pane.source_attachment_id = "agent-terminal"
	add_child_autofree(_pane)
	await get_tree().process_frame

func _event(event_name: String, extra: Dictionary = {}, session := "s1", seq := -1) -> Dictionary:
	var event := {"name": event_name}
	event.merge(extra)
	var envelope := {"omp_session_id": session, "event": event}
	if seq >= 0:
		envelope["seq"] = seq
	return envelope

func test_pane_type_is_reasoning():
	assert_eq(_pane._pane_type(), "reasoning")
	assert_eq(_pane._default_title(), "Reasoning")

## The export default is where a palette-spawned Reasoning pane starts: it
## follows the shipped built-in's terminal id, not a tool's, so the generic
## workspace pairs without the user renaming anything.
func test_default_source_is_the_built_in_agent_terminal():
	var pane := ReasoningPane.new()
	assert_eq(pane.source_attachment_id, "agent-terminal")
	pane.free()

func test_never_accepts_concept_captures():
	assert_false(_pane.can_receive_content())
	assert_false(_pane.receive_content("should not start"))

func test_ignores_events_from_other_attachments():
	_pane.receive_agent_event(_event("session.bound"), "other-terminal")
	assert_string_contains(_pane._status.text, "Listening for agent events")
	assert_eq(_pane._turns.size(), 0)

func test_projects_reasoning_deltas_from_attached_terminal():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "Inspecting output"}), "agent-terminal")
	await get_tree().create_timer(0.1).timeout
	assert_eq(_pane._turns.size(), 1)
	assert_string_contains(_pane._turns[0]["text"], "Inspecting output")
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "Inspecting output")
	assert_false(_pane._view_at(0).scroll_active)
	assert_false(_pane._view_at(0).fit_content)
	assert_eq(_pane._status.text, "Reasoning…")
	assert_false(_pane._fold_at(0).folded)

	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	assert_eq(_pane._status.text, "Done")
	assert_eq(_pane._turns[0]["status"], "done")
	assert_false(_pane._view_at(0).scroll_following)

func test_two_turns_keep_history_in_collapsed_fold():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "first thought"}), "agent-terminal")
	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "second thought"}), "agent-terminal")
	await get_tree().create_timer(0.1).timeout

	assert_eq(_pane._turns.size(), 2)
	assert_eq(_pane._turns[0]["text"], "first thought")
	assert_eq(_pane._turns[0]["status"], "done")
	assert_eq(_pane._turns[1]["text"], "second thought")
	assert_eq(_pane._turns[1]["status"], "streaming")
	assert_true(_pane._fold_at(0).folded)
	assert_false(_pane._fold_at(1).folded)
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "first thought")
	assert_string_contains(_pane._view_at(1).get_parsed_text(), "second thought")
	assert_string_contains(_pane._fold_at(0).title, "Turn 1")
	assert_string_contains(_pane._fold_at(1).title, "Turn 2")

func test_empty_settle_keeps_stub_fold():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	assert_eq(_pane._turns.size(), 1)
	assert_eq(_pane._turns[0]["status"], "empty")
	assert_eq(_pane._turns[0]["text"], "")
	assert_eq(_pane._status.text, "No reasoning emitted")
	assert_not_null(_pane._fold_at(0))
	assert_string_contains(_pane._fold_at(0).title, "No reasoning")

func test_new_omp_session_id_clears_folds():
	_pane.receive_agent_event(_event("session.bound"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "old session"}), "agent-terminal")
	assert_eq(_pane._turns.size(), 1)

	_pane.receive_agent_event(_event("session.bound", {}, "s2"), "agent-terminal")
	assert_eq(_pane._turns.size(), 0)
	assert_eq(_pane._status.text, "Attached to agent session")
	assert_eq(_pane._turn_list.get_child_count(), 0)

func test_same_session_bound_keeps_folds():
	_pane.receive_agent_event(_event("session.bound"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "keep me"}), "agent-terminal")
	_pane.receive_agent_event(_event("session.bound"), "agent-terminal")
	assert_eq(_pane._turns.size(), 1)
	assert_eq(_pane._turns[0]["text"], "keep me")

func test_layout_state_omits_turns_and_session_id():
	_pane.receive_agent_event(_event("session.bound"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "secret thinking"}), "agent-terminal")
	var state: Dictionary = _pane._get_layout_state()
	assert_eq(state.get("source_attachment_id"), "agent-terminal")
	assert_false(state.has("turns"))
	assert_false(state.has("omp_session_id"))
	assert_false(JSON.stringify(state).contains("secret thinking"))
	assert_false(JSON.stringify(state).contains("s1"))

func test_omp_turn_index_events_do_not_relabel_history():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "x"}), "agent-terminal")
	_pane.receive_agent_event(_event("turn.started", {"turn_index": 42}), "agent-terminal")
	await get_tree().create_timer(0.05).timeout
	assert_string_contains(_pane._fold_at(0).title, "Turn 1")

func test_rebind_updates_status_after_shutdown():
	_pane.receive_agent_event(_event("session.bound", {"emitted_at_ms": 1000}), "agent-terminal")
	assert_eq(_pane._status.text, "Attached to agent session")
	_pane.receive_agent_event(_event("session.shutdown", {"emitted_at_ms": 2000}), "agent-terminal")
	assert_eq(_pane._status.text, "Agent session ended")
	_pane.receive_agent_event(_event("session.bound", {"emitted_at_ms": 3000}), "agent-terminal")
	assert_eq(_pane._status.text, "Attached to agent session")

func test_stale_shutdown_after_rebind_is_ignored():
	_pane.receive_agent_event(_event("session.bound", {"emitted_at_ms": 3000}), "agent-terminal")
	_pane.receive_agent_event(_event("session.shutdown", {"emitted_at_ms": 1000}), "agent-terminal")
	assert_eq(_pane._status.text, "Attached to agent session")

func test_repeated_empty_agent_started_reuses_live_turn():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	assert_eq(_pane._turns.size(), 1)
	assert_string_contains(_pane._fold_at(0).title, "Turn 1")

func test_reasoning_delta_before_agent_started_keeps_text_on_one_turn():
	_pane.receive_agent_event(_event("thinking.delta", {"text": "early thought"}, "s1", 1), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started", {}, "s1", 2), "agent-terminal")
	assert_eq(_pane._turns.size(), 1)
	assert_eq(_pane._turns[0]["text"], "early thought")
	# Streaming renders are coalesced; the view catches up after the delay.
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.05).timeout
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "early thought")

func test_monotonic_seq_envelopes_still_render():
	_pane.receive_agent_event(_event("session.bound", {}, "s1", 1), "agent-terminal")
	_pane.receive_agent_event(_event("tool.call", {"tool_name": "bash"}, "s1", 2), "agent-terminal")
	_pane.receive_agent_event(_event("agent.started", {}, "s1", 3), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "seq path"}, "s1", 4), "agent-terminal")
	assert_eq(_pane._turns[0]["text"], "seq path")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.05).timeout
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "seq path")

## A streaming turn re-parses its accumulated markdown at most once per
## RENDER_DELAY: the old path called render_now per delta, so a fast stream
## re-parsed the whole turn (and every other turn) for every token.
func test_streaming_deltas_render_coalesced():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	for i in 30:
		_pane.receive_agent_event(_event("thinking.delta", {"text": "chunk-%d " % i}), "agent-terminal")
	# The model is complete immediately ...
	assert_string_contains(_pane._turns[0]["text"], "chunk-29")
	# ... while the view has not been re-parsed for the burst yet.
	assert_false(str(_pane._view_at(0).get_parsed_text()).contains("chunk-29"),
		"a delta burst must not render synchronously")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.05).timeout
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "chunk-0 ")
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "chunk-29")

## A completed turn is static: streaming a new turn must not reparse it. The
## old `_refresh_turn_layout` re-issued `set_markdown` for every turn on every
## delta, which re-rendered the whole accordion (and cleared any selection).
func test_a_streaming_turn_does_not_re_render_completed_turns():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("thinking.delta", {"text": "first"}), "agent-terminal")
	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.1).timeout

	var first_view: MarkdownView = _pane._view_at(0)
	watch_signals(first_view)

	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	for i in 5:
		_pane.receive_agent_event(
			_event("thinking.delta", {"text": "second %d " % i}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.2).timeout

	assert_eq(get_signal_emit_count(first_view, "rendered"), 0,
		"a completed turn must not be re-rendered while another streams")
	assert_string_contains(_pane._view_at(1).get_parsed_text(), "second 4")


## Selection is the copy path. A streaming render replaces the body and would
## drop it, so the view holds the pending render while text is selected.
func test_a_selection_survives_a_streaming_render():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(
		_event("thinking.delta", {"text": "first selection"}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.1).timeout

	var view: MarkdownView = _pane._view_at(0)
	view.select_all()
	var selected: String = view.get_selected_text()
	assert_string_contains(selected, "first selection", "the body must be selectable")

	view.set_markdown("replacement text")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.15).timeout
	assert_eq(view.get_selected_text(), selected,
		"a streaming render must not clear the selection")
	assert_string_contains(view.get_parsed_text(), "first selection",
		"the pending render waits for the selection")

	view.deselect()
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.15).timeout
	assert_string_contains(view.get_parsed_text(), "replacement text",
		"and it lands once the selection is released")


## The retention cap is a setting, not a silent data loss: the cut and its
## reason are visible in the turn.
func test_the_turn_cap_is_visible():
	_pane.max_turn_bytes = 32
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(
		_event("thinking.delta", {"text": "x".repeat(80)}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.1).timeout

	assert_true(_pane._turns[0].get("truncated", false), "the record says it was cut")
	assert_lte(_pane._turns[0]["text"].to_utf8_buffer().size(), 32)
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "limit",
		"the view must say why the turn stops")


## A byte cap that lands exactly after a complete UTF-8 sequence keeps it;
## only a sequence the cap split is dropped (no replacement glyph).
func test_the_turn_cap_keeps_complete_trailing_utf8():
	var cases := [
		["éx", 2, "é"],
		["a中b", 4, "a中"],
		["a😀b", 5, "a😀"],
		["aéx", 2, "a"],
		["a中b", 3, "a"],
		["a😀b", 4, "a"],
		["é", 1, ""],
		["plain", 5, "plain"],
	]
	for c in cases:
		var got: String = _pane._truncate_utf8(c[0], int(c[1]))
		assert_eq(got, c[2], "cap %d of %s" % [c[1], c[0]])
		assert_false(got.contains("\uFFFD"), "no replacement glyph for %s" % [c[0]])


## The idle instructions contain the protocol probe command; a Label could not
## be selected, so a user had to retype it.
func test_the_status_instructions_can_be_selected_and_copied():
	var status = _pane._status
	assert_true(status is RichTextLabel, "the status must be selectable text")
	assert_true(status.selection_enabled)
	assert_true(status.context_menu_enabled, "right-click Copy must be available")
	status.select_all()
	assert_string_contains(status.get_selected_text(), "echo $GPTY_EVENT_PROTOCOL")


## Live output follows the newest line like a log viewer. The old check
## re-measured "is the bar near the bottom" when the scroll ran — after a
## render had grown the content — so a multi-line growth stopped the follow.
## The pane tracks intent instead: a user scroll-up pauses it, returning to
## the bottom (or a new turn) resumes it.
func test_a_live_turn_follows_the_bottom_until_the_user_scrolls_up():
	var host := Control.new()
	host.size = Vector2(420, 320)
	add_child_autofree(host)
	var pane := ReasoningPane.new()
	pane.source_attachment_id = "agent-terminal"
	host.add_child(pane)
	pane.size = Vector2(420, 320)
	await get_tree().process_frame
	await get_tree().process_frame

	pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	for i in 40:
		pane.receive_agent_event(
			_event("thinking.delta", {"text": "reasoning line %d\n" % i}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.35).timeout

	var bar := pane._turn_scroll.get_v_scroll_bar()
	assert_gt(bar.max_value, bar.page, "the content must overflow the viewport")
	assert_gte(bar.value + bar.page, bar.max_value - 2.0,
		"a live turn is followed to the bottom")

	# The user scrolls up: the next growth must not yank them back.
	pane._turn_scroll.scroll_vertical = 0
	await get_tree().process_frame
	assert_false(pane._follow_live, "scrolling up clears follow")
	for i in 10:
		pane.receive_agent_event(
			_event("thinking.delta", {"text": "more %d\n" % i}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.35).timeout
	assert_eq(bar.value, 0, "a deliberate scroll-up is not overridden")

	# Returning to the bottom re-arms it.
	pane._turn_scroll.scroll_vertical = int(bar.max_value)
	await get_tree().process_frame
	assert_true(pane._follow_live, "scrolling back to the bottom re-arms follow")
	for i in 10:
		pane.receive_agent_event(
			_event("thinking.delta", {"text": "tail %d\n" % i}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.35).timeout
	assert_gte(bar.value + bar.page, bar.max_value - 2.0, "it follows again")


## Shrinking the pane must re-wrap: the accordion used to pin every view's
## minimum width to the width its height was last measured at, so a narrower
## pane kept the old layout and clipped the right side.
func test_narrowing_the_pane_rewraps_the_turn_text():
	var host := Control.new()
	host.size = Vector2(420, 320)
	add_child_autofree(host)
	var pane := ReasoningPane.new()
	pane.source_attachment_id = "agent-terminal"
	host.add_child(pane)
	pane.size = host.size
	await get_tree().process_frame
	await get_tree().process_frame

	pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	pane.receive_agent_event(
		_event("thinking.delta", {"text": "word ".repeat(120)}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.2).timeout

	var view := pane._view_at(0)
	var fold := pane._fold_at(0)
	var wide := view.size.x
	var tall := fold.size.y
	assert_gt(wide, 0.0, "the view must have been laid out")
	assert_gt(tall, 0.0, "the fold must have measured its content")

	pane.size = Vector2(220, 320)
	await get_tree().create_timer(0.15).timeout

	assert_lt(view.size.x, wide, "the view must follow the pane narrower")
	assert_gt(fold.size.y, tall, "the taller wrapped text must grow the fold")


## The status is a fit-content RichTextLabel with autowrap: it must keep
## following the pane's width and growing its height, never hold the width it
## was last laid out at.
func test_narrowing_the_pane_rewraps_the_idle_status():
	var host := Control.new()
	host.size = Vector2(420, 320)
	add_child_autofree(host)
	var pane := ReasoningPane.new()
	pane.source_attachment_id = "agent-terminal"
	host.add_child(pane)
	pane.size = host.size
	await get_tree().process_frame
	await get_tree().process_frame

	var status: RichTextLabel = pane._status
	var wide := status.size.x
	var tall := status.get_content_height()
	assert_gt(wide, 0.0, "the status must have been laid out")

	pane.size = Vector2(220, 320)
	await get_tree().create_timer(0.15).timeout

	assert_lt(status.size.x, wide, "the status must follow the pane narrower")
	assert_lt(status.size.x, 220.0,
		"the status must fit the narrower pane, not stop at its content width")
	assert_gt(status.get_content_height(), tall, "the idle text must wrap onto more lines")


## A pane font-size change must reach text already on screen: the height cache
## is keyed on width only, and the base setter skips a pane with no `_font`.
func test_a_font_size_change_re_measures_existing_turns():
	var host := Control.new()
	host.size = Vector2(420, 320)
	add_child_autofree(host)
	var pane := ReasoningPane.new()
	pane.source_attachment_id = "agent-terminal"
	host.add_child(pane)
	pane.size = host.size
	await get_tree().process_frame
	await get_tree().process_frame

	pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	pane.receive_agent_event(
		_event("thinking.delta", {"text": "word ".repeat(120)}), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.2).timeout

	var view := pane._view_at(0)
	var tall := view.get_content_height()
	assert_gt(tall, 0)

	pane.apply_settings({"font_size": 24})
	await get_tree().create_timer(0.15).timeout

	assert_eq(view.get_theme_font_size("normal_font_size"), 24)
	assert_gt(view.get_content_height(), tall, "the larger font must grow the measured height")

# ── Tool chips and turn cards (GUI-203) ────────────────────────────────

func _chips_at(index: int) -> Array:
	var fold: FoldableContainer = _pane._fold_at(index)
	if fold == null:
		return []
	var chips: HFlowContainer = fold.find_child("ToolChips", true, false) as HFlowContainer
	if chips == null:
		return []
	return chips.get_children()

func _chip_named(index: int, tool_name: String) -> PanelContainer:
	for node in _chips_at(index):
		if not (node is PanelContainer):
			continue
		var label: Label = node.find_child("ChipLabel", true, false) as Label
		if label != null and label.text == tool_name:
			return node
	return null

func test_tool_calls_render_as_chips_and_flip_by_call_id():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(
		_event("thinking.delta", {"text": "Checking the logs first."}), "agent-terminal")
	_pane.receive_agent_event(
		_event("tool.call", {"tool_call_id": "call-1", "tool_name": "read"}),
		"agent-terminal")
	var chip := _chip_named(0, "read")
	assert_not_null(chip, "a tool.call adds a chip to the live turn")
	if chip == null:
		return
	assert_eq(chip.theme_type_variation, UiTheme.TOOL_CHIP_RUNNING)
	assert_eq(chip.accessibility_name, "Tool read, running")
	assert_eq(chip.tooltip_text, "call-1", "the tooltip carries the call id")
	assert_eq(_pane._turns[0]["tools"].size(), 1)

	# A repeated call replaces by id instead of duplicating the chip.
	_pane.receive_agent_event(
		_event("tool.call", {"tool_call_id": "call-1", "tool_name": "read"}),
		"agent-terminal")
	assert_eq(_pane._turns[0]["tools"].size(), 1)

	_pane.receive_agent_event(
		_event("tool.finished", {"tool_call_id": "call-1", "tool_name": "read",
			"is_error": false}),
		"agent-terminal")
	chip = _chip_named(0, "read")
	assert_not_null(chip)
	if chip != null:
		assert_eq(chip.theme_type_variation, UiTheme.TOOL_CHIP_DONE)
		assert_eq(chip.accessibility_name, "Tool read, done")

	_pane.receive_agent_event(
		_event("tool.call", {"tool_call_id": "call-2", "tool_name": "bash"}),
		"agent-terminal")
	_pane.receive_agent_event(
		_event("tool.finished", {"tool_call_id": "call-2", "tool_name": "bash",
			"is_error": true}),
		"agent-terminal")
	var failed := _chip_named(0, "bash")
	assert_not_null(failed)
	if failed != null:
		assert_eq(failed.theme_type_variation, UiTheme.TOOL_CHIP_ERROR)
		assert_eq(failed.accessibility_name, "Tool bash, error")

	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	assert_eq(_pane._turns[0]["status"], "done")
	assert_eq(_pane._turns[0]["tools"].size(), 2)
	var card := _pane._fold_at(0).find_child("Card", true, false) as PanelContainer
	var heading := UiWidgets.card_title(card)
	assert_not_null(heading, "the fold content is a turn card")
	if heading != null:
		assert_string_contains(heading.text, "Done", "the card title carries the turn status")

func test_tool_calls_stay_out_of_markdown_and_never_rerender_a_completed_turn():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(
		_event("thinking.delta", {"text": "first thought"}), "agent-terminal")
	_pane.receive_agent_event(_event("agent.settled"), "agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.1).timeout

	var first_view: MarkdownView = _pane._view_at(0)
	watch_signals(first_view)
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	var live_view: MarkdownView = _pane._view_at(1)
	watch_signals(live_view)
	_pane.receive_agent_event(
		_event("tool.call", {"tool_call_id": "c1", "tool_name": "grep"}),
		"agent-terminal")
	_pane.receive_agent_event(
		_event("tool.finished", {"tool_call_id": "c1", "tool_name": "grep"}),
		"agent-terminal")
	await get_tree().create_timer(MarkdownView.RENDER_DELAY + 0.1).timeout

	assert_eq(get_signal_emit_count(first_view, "rendered"), 0,
		"a tool update must not re-parse a completed turn")
	assert_eq(get_signal_emit_count(live_view, "rendered"), 0,
		"tool calls never join the Markdown text stream")
	assert_string_contains(_pane._view_at(0).get_parsed_text(), "first thought")
	assert_eq(_pane._turns[1]["text"], "", "tool metadata is not turn text")
	assert_false(str(_pane._view_at(1).get_parsed_text()).contains("grep"))

func test_idless_tool_calls_append_distinct_chips_and_ignore_idless_finishes():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	_pane.receive_agent_event(_event("tool.call", {"tool_name": "bash"}), "agent-terminal")
	_pane.receive_agent_event(_event("tool.call", {"tool_name": "read"}), "agent-terminal")
	assert_eq(_pane._turns[0]["tools"].size(), 2,
		"without a tool_call_id each call is its own chip")
	assert_eq(_chips_at(0).size(), 2)
	_pane.receive_agent_event(
		_event("tool.finished", {"tool_name": "bash", "is_error": true}),
		"agent-terminal")
	assert_eq(_pane._turns[0]["tools"][0]["state"], "running",
		"an id-less finish must not flip an unrelated chip")
	assert_eq(_pane._turns[0]["tools"][1]["state"], "running")

func test_a_tool_call_after_shutdown_rebinds_the_session_status():
	_pane.receive_agent_event(_event("session.bound"), "agent-terminal")
	_pane.receive_agent_event(_event("session.shutdown"), "agent-terminal")
	assert_eq(_pane._status.text, "Agent session ended")
	_pane.receive_agent_event(
		_event("tool.call", {"tool_call_id": "late", "tool_name": "bash"}),
		"agent-terminal")
	assert_eq(_pane._status.text, "Attached to agent session",
		"a post-shutdown tool event rebinds instead of contradicting the ended status")
	assert_false(_pane._session_ended)

func test_eight_tool_chips_are_shown_plus_an_overflow_label():
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	for i in 9:
		_pane.receive_agent_event(
			_event("tool.call", {"tool_call_id": "c%d" % i, "tool_name": "tool%d" % i}),
			"agent-terminal")
	assert_eq(_pane._turns[0]["tools"].size(), 9)
	var chips := _chips_at(0)
	var panels := 0
	var more: Label = null
	for node in chips:
		if node is PanelContainer:
			panels += 1
		elif node is Label and node.name == "MoreTools":
			more = node
	assert_eq(panels, 8, "the chip row caps at eight chips")
	assert_not_null(more, "the overflow shows a +N label")
	if more != null:
		assert_eq(more.text, "+1")
	assert_eq(chips.size(), 9, "eight chips plus one overflow label")

func test_a_new_turn_card_arrives_alpha_only_and_pins():
	var previous := SettingsManager.cfg_motion
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_pane.receive_agent_event(_event("agent.started"), "agent-terminal")
	var fold: FoldableContainer = _pane._fold_at(0)
	assert_not_null(fold)
	if fold == null:
		SettingsManager.cfg_motion = previous
		return
	assert_true(fold.has_meta(UiMotion.ARRIVAL_META), "a new turn arrives")
	assert_almost_eq(fold.modulate.a, 0.0, 0.01, "the arrival starts transparent")
	assert_almost_eq(fold.position.y, 0.0, 0.0001,
		"the arrival is alpha-only; a rise inside a container would fight layout")
	UiMotion.pin_arrival(fold, 0.5)
	var half: float = fold.modulate.a
	assert_gt(half, 0.0, "the pinned frame is past the start")
	assert_lt(half, 1.0, "and before the end")
	await get_tree().create_timer(0.2).timeout
	assert_almost_eq(fold.modulate.a, half, 0.001, "the pinned arrival stays frozen")
	SettingsManager.cfg_motion = previous
