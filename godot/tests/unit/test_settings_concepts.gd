extends GutTest
# Settings Concepts tab — list container must exist so saving a concept
# cannot null-deref `_concept_list` (that crashed the app on Add Concept).

class MockWorkspace extends Control:
	func get_terminal_for_ffi() -> Node:
		return null

var _ws: MockWorkspace
var _panel: SettingsPanel

func before_each():
	MockAutoloads.setup()
	_ws = MockWorkspace.new()
	add_child_autofree(_ws)
	_panel = SettingsPanel.new(_ws)
	add_child_autofree(_panel)
	await get_tree().process_frame

func after_each():
	MockAutoloads.teardown()

func test_concept_list_is_created():
	assert_not_null(_panel._concept_list, "Concepts tab must own a list VBox")
	assert_true(_panel._concept_list.is_inside_tree())

func test_refresh_concept_list_does_not_crash_without_terminal():
	_panel._concept_terminal = null
	_panel._refresh_concept_list()
	assert_eq(_panel._concept_list.get_child_count(), 0)

func test_refresh_survives_null_list():
	_panel._concept_list = null
	_panel._refresh_concept_list()
	assert_null(_panel._concept_list, "refresh must not resurrect a null list")
	# Recovery: a freshly assigned list still refreshes cleanly.
	_panel._concept_list = VBoxContainer.new()
	_panel._concept_terminal = null
	_panel._refresh_concept_list()
	assert_eq(_panel._concept_list.get_child_count(), 0,
		"refresh with no terminal must yield no rows")

# ── Provenance ─────────────────────────────────────────────────────────

## The row *A concept row's provenance tooltip can never show*: the provenance
## sits on the label a reader points at, and that label has to stop the mouse —
## a `Label` defaults to `MOUSE_FILTER_IGNORE`, which the viewport's tooltip
## lookup skips. Built through the row builder, because a terminal is the only
## thing that makes the refreshed list produce any row at all.
func test_a_plugin_concepts_provenance_is_a_readable_tooltip():
	var row := _panel._make_concept_row(
		{"name": "cat", "trigger": "reached", "enabled": true}, true,
		"From plugin gpty-omp (revision abc123)", 0)
	var lbl := row.get_node_or_null("ConceptName") as Label
	assert_not_null(lbl, "the row carries its name label")
	if lbl == null:
		return
	assert_eq(lbl.tooltip_text, "From plugin gpty-omp (revision abc123)",
		"the sentence explaining where the rule came from is on the row's text")
	assert_eq(lbl.mouse_filter, Control.MOUSE_FILTER_STOP,
		"a MOUSE_FILTER_IGNORE label is never a hover target, so the tooltip would never show")

## A rule the user wrote came from nowhere, so the provenance slot instead
## carries the full `name → trigger`: the row clips at the card's width
## (GUI-219 held a long pattern the section open past the content host), and
## an ellipsized text with no hover is text nobody can finish reading.
func test_a_concept_without_a_source_tooltips_its_full_text():
	var row := _panel._make_concept_row({"name": "mine", "trigger": "x"}, true, "", 0)
	var lbl := row.get_node_or_null("ConceptName") as Label
	assert_not_null(lbl)
	if lbl == null:
		return
	assert_eq(lbl.tooltip_text, "mine  →  x")
	assert_eq(lbl.mouse_filter, Control.MOUSE_FILTER_STOP,
		"the hover target is the clipped label itself")

# ── Editing and renaming ───────────────────────────────────────────────

func _merged_index(concept_name: String) -> int:
	var merged = ConceptManager.get_concepts()
	for i in merged.size():
		if merged[i] is Dictionary and merged[i].get("name", "") == concept_name:
			return i
	return -1

func _concept_named(concepts: Array, concept_name: String):
	for c in concepts:
		if c is Dictionary and c.get("name", "") == concept_name:
			return c
	return null

func test_renaming_a_concept_updates_it_in_place():
	ConceptManager.save_state([
		{"name": "A", "trigger": "a-trigger", "enabled": true,
		 "actions": [{"target": "note"}], "conditions": []}], {})
	var idx := _merged_index("A")
	assert_gt(idx, -1, "the seeded concept is listed")
	if idx < 0:
		return
	_panel._save_concept(idx, "B", "b-trigger", "note", true)
	var user = ConceptManager._load_from_file()
	assert_eq(user.size(), 1,
		"a rename must replace the original entry instead of appending beside it")
	assert_null(_concept_named(user, "A"), "the old name must not stay in the store")
	assert_not_null(_concept_named(user, "B"), "the renamed concept is stored")
	var merged = ConceptManager.get_concepts()
	assert_null(_concept_named(merged, "A"), "the old concept must not stay live")
	assert_not_null(_concept_named(merged, "B"), "the renamed concept is listed")

func test_renaming_a_concept_onto_an_existing_name_replaces_the_duplicate():
	ConceptManager.save_state([
		{"name": "A", "trigger": "a-trigger", "enabled": true,
		 "actions": [{"target": "note"}], "conditions": []},
		{"name": "B", "trigger": "old-b-trigger", "enabled": true,
		 "actions": [{"target": "note"}], "conditions": []}], {})
	var idx := _merged_index("A")
	assert_gt(idx, -1, "the seeded concept is listed")
	if idx < 0:
		return
	_panel._save_concept(idx, "B", "new-trigger", "note", true)
	var user = ConceptManager._load_from_file()
	assert_eq(user.size(), 1,
		"renaming onto an existing name must not leave two entries sharing it")
	var saved = _concept_named(user, "B")
	assert_not_null(saved)
	if saved != null:
		assert_eq(saved.get("trigger", ""), "new-trigger",
			"the renamed entry wins over the stale entry")
	assert_null(_concept_named(user, "A"), "the old name must not stay in the store")
	var merged = ConceptManager.get_concepts()
	var live = _concept_named(merged, "B")
	assert_not_null(live)
	if live != null:
		assert_eq(live.get("trigger", ""), "new-trigger",
			"the merge must expose the renamed rule's overlay")

func test_editing_a_shipped_concept_keeps_one_override():
	var idx := _merged_index("cat_command")
	assert_gt(idx, -1, "the shipped concept is listed")
	if idx < 0:
		return
	_panel._save_concept(idx, "cat_command", "custom-trigger", "note", true)
	var user = ConceptManager._load_from_file()
	assert_eq(user.size(), 1, "editing a shipped rule writes one user override")
	var merged = ConceptManager.get_concepts()
	var cat = _concept_named(merged, "cat_command")
	assert_not_null(cat)
	if cat == null:
		return
	assert_eq(cat.get("trigger", ""), "custom-trigger")

func test_renaming_a_shipped_concept_disables_the_old_rule():
	var idx := _merged_index("cat_command")
	assert_gt(idx, -1, "the shipped concept is listed")
	if idx < 0:
		return
	_panel._save_concept(idx, "renamed_cat", "cat-trigger", "note", true)
	var user = ConceptManager._load_from_file()
	var old = _concept_named(user, "cat_command")
	assert_not_null(old, "renaming a shipped rule tombstones the old name")
	if old != null:
		assert_false(old.get("enabled", true), "the old shipped rule must be disabled")
	assert_not_null(_concept_named(user, "renamed_cat"), "the renamed rule is stored")
	var merged = ConceptManager.get_concepts()
	var live_old = _concept_named(merged, "cat_command")
	assert_not_null(live_old, "the shipped default is still listed as a tombstone")
	if live_old != null:
		assert_false(live_old.get("enabled", true), "the old rule must not stay active")
	assert_not_null(_concept_named(merged, "renamed_cat"), "the renamed rule is live")

func test_inserting_a_concept_with_an_existing_name_replaces_it():
	ConceptManager.save_state([
		{"name": "A", "trigger": "old-trigger", "enabled": true,
		 "actions": [{"target": "note"}], "conditions": []}], {})
	_panel._save_concept(-1, "A", "new-trigger", "note", true)
	var user = ConceptManager._load_from_file()
	assert_eq(user.size(), 1, "a genuine insert still matches an existing user name")
	var saved = _concept_named(user, "A")
	assert_not_null(saved)
	if saved != null:
		assert_eq(saved.get("trigger", ""), "new-trigger")

func test_renaming_a_disabled_shipped_rule_keeps_the_default_off():
	ConceptManager.save_state([{"name": "cat_command", "enabled": false}], {})
	var idx := _merged_index("cat_command")
	assert_gt(idx, -1, "the shipped concept is listed")
	if idx < 0:
		return
	_panel._save_concept(idx, "renamed_cat", "cat-trigger", "note", true)
	var merged = ConceptManager.get_concepts()
	var old = _concept_named(merged, "cat_command")
	assert_not_null(old)
	if old != null:
		assert_false(old.get("enabled", true),
			"renaming a disabled shipped rule must not reactivate the default")
	assert_not_null(_concept_named(merged, "renamed_cat"), "the renamed rule is live")
