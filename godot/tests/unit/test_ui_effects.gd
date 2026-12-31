extends GutTest
# The closed terminal-effect table: ids, the intensity policy and the two
# sanitizers behind Settings -> Appearance -> Effects and the concept cues.
#
# The seam test at the top is the one that matters most: `pane_types.gd` carries
# a literal copy of the id list because that script is compiled by `-s` entry
# points before autoloads exist (and `UiEffects` names `SettingsManager`). A new
# effect id has to reach both places, and this is what says so.

func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	SettingsManager.cfg_reactive_effects = {}
	SettingsManager.cfg_reactive_effects_enabled = true

func after_each():
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	SettingsManager.cfg_reactive_effects = {}
	SettingsManager.cfg_reactive_effects_enabled = true
	MockAutoloads.teardown()

func test_the_ambient_ids_are_the_pane_schema_values():
	assert_eq(PaneTypes.TERMINAL_SETTINGS["effect"]["values"], UiEffects.AMBIENT_IDS,
		"the pane schema and the effect table must list the same ids")
	assert_eq(int(PaneTypes.TERMINAL_SETTINGS["effect_intensity"]["max"]), UiEffects.FULL,
		"the schema ceiling is the intensity vocabulary's top")

func test_an_unknown_effect_falls_back_to_the_default():
	assert_eq(UiEffects.sanitize_ambient("blur"), UiEffects.DEFAULT_AMBIENT)
	assert_eq(UiEffects.sanitize_ambient(""), UiEffects.DEFAULT_AMBIENT)
	assert_eq(UiEffects.sanitize_ambient("grain"), "grain")
	SettingsManager.cfg_effect = "nonsense"
	assert_eq(UiEffects.ambient_id(), UiEffects.DEFAULT_AMBIENT,
		"the reader sanitizes a store another build wrote")

func test_the_level_clamps_and_strength_is_half_at_subtle():
	SettingsManager.cfg_effect_intensity = 99
	assert_eq(UiEffects.level(), UiEffects.FULL, "the level clamps from above")
	assert_eq(UiEffects.strength(), 1.0, "Full is the shader's declared amplitude")
	SettingsManager.cfg_effect_intensity = UiEffects.SUBTLE
	assert_eq(UiEffects.strength(), 0.5, "Subtle is half of it")
	SettingsManager.cfg_effect_intensity = -5
	assert_eq(UiEffects.level(), UiEffects.OFF, "the level clamps from below")
	assert_eq(UiEffects.strength(), 0.0, "Off draws no effect")

func test_every_ambient_entry_declares_a_shader_a_budget_and_a_rate():
	for id in UiEffects.AMBIENT_IDS:
		var entry: Dictionary = UiEffects.AMBIENT[id]
		assert_true(entry["shader"] is Shader, "%s must preload a Shader" % id)
		assert_false(str(entry.get("label", "")).is_empty(), "%s must declare a label" % id)
		assert_false(str(entry.get("hint", "")).is_empty(), "%s must declare a hint" % id)
		if bool(entry["animated"]):
			assert_gt(float(entry["budget_ms_1080p"]), 0.0,
				"%s must declare a 1080p frame budget" % id)
			assert_gt(float(entry["budget_ms_4k"]), 0.0,
				"%s must declare a 4K frame budget" % id)
			assert_true(int(entry["hz"]) > 0 and int(entry["hz"]) <= 30,
				"%s is animated and must render at 30 Hz or less" % id)
		else:
			assert_eq(float(entry["budget_ms_1080p"]), 0.0,
				"%s is static: it is not evaluated per frame" % id)
			assert_eq(float(entry["budget_ms_4k"]), 0.0)
			assert_eq(int(entry["hz"]), 0, "%s is static and must not tick" % id)

func test_the_table_carries_the_closed_vocabulary():
	assert_eq(UiEffects.AMBIENT_IDS,
		["crt", "grain", "vignette", "aurora", "smoke", "fog", "snow", "rain", "ember",
			"dither", "blueprint"],
		"the picker order is the registry order")
	assert_eq(UiEffects.AMBIENT_IDS.size(), UiEffects.AMBIENT.size(),
		"every listed id has one entry and no unlisted entry exists")
	for id in UiEffects.AMBIENT_IDS:
		assert_true(UiEffects.AMBIENT.has(id), "%s is in the closed table" % id)

func test_every_entry_preloads_a_shader_under_the_effects_directory():
	for id in UiEffects.AMBIENT_IDS:
		var shader: Shader = UiEffects.AMBIENT[id]["shader"]
		assert_true(shader.resource_path.begins_with("res://shaders/effects/"),
			"%s preloads an effect file, not a runtime string: %s" % [id, shader.resource_path])

func test_the_bench_preloads_the_same_effect_shaders():
	# `effect_bench.gd` is a `-s` entry point and preloads its own table by
	# path; its look and timing modes must know every id UiEffects ships.
	var script: Script = load("res://tests/bench/effect_bench.gd")
	assert_not_null(script, "effect_bench.gd must load")
	if script == null:
		return
	var constants: Dictionary = script.get_script_constant_map()
	var shaders: Dictionary = constants.get("SHADERS", {})
	assert_eq(shaders.size(), UiEffects.AMBIENT_IDS.size(),
		"effect_bench's SHADERS lists every ambient id and no other")
	for id in UiEffects.AMBIENT_IDS:
		assert_true(shaders.has(id), "%s is in effect_bench's SHADERS" % id)
		if not shaders.has(id):
			continue
		assert_true(shaders[id] is Shader, "%s preloads a Shader in effect_bench" % id)
		if shaders[id] is Shader:
			var expected: Shader = UiEffects.AMBIENT[id]["shader"]
			assert_eq((shaders[id] as Shader).resource_path, expected.resource_path,
				"%s preloads the same shader as UiEffects.AMBIENT" % id)

func test_the_pane_effect_is_gated_by_the_scope():
	SettingsManager.cfg_effect = "aurora"
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	assert_eq(UiEffects.pane_ambient_id(), "aurora", "panes-only paints the id")
	assert_false(UiEffects.sidebar_in_scope())
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_BOTH
	assert_eq(UiEffects.pane_ambient_id(), "aurora")
	assert_true(UiEffects.sidebar_in_scope())
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_SIDEBAR
	assert_eq(UiEffects.pane_ambient_id(), "", "sidebar-only draws no pane effect")
	assert_true(UiEffects.sidebar_in_scope())
	assert_false(UiEffects.panes_in_scope())

func test_the_scope_is_clamped():
	SettingsManager.cfg_effect_scope = 99
	assert_eq(UiEffects.scope(), UiEffects.SCOPE_SIDEBAR)
	SettingsManager.cfg_effect_scope = -4
	assert_eq(UiEffects.scope(), UiEffects.SCOPE_PANES)

func test_the_reactive_table_declares_shape_kind_and_default_tone():
	assert_eq(UiEffects.TONES, ["ACCENT", "SUCCESS", "WARNING", "DANGER"])
	assert_eq(UiEffects.REACTIVE_IDS,
		["tint", "pulse", "particles", "edge_sweep", "smoke_puff", "corner_flare"],
		"the picker order is the registry order")
	assert_eq(UiEffects.REACTIVE_IDS.size(), UiEffects.REACTIVE.size(),
		"every listed shape has one entry and no unlisted entry exists")
	for id in UiEffects.REACTIVE_IDS:
		var entry: Dictionary = UiEffects.REACTIVE[id]
		for key in ["label", "kind", "default_tone", "hint"]:
			assert_true(entry.has(key), "%s must declare %s" % [id, key])
		assert_false(str(entry.get("label", "")).is_empty(), "%s needs a label" % id)
		assert_false(str(entry.get("kind", "")).is_empty(), "%s needs a draw kind" % id)
		assert_false(str(entry.get("hint", "")).is_empty(), "%s needs a hint" % id)
		assert_true(UiEffects.TONES.has(str(entry.get("default_tone", ""))),
			"%s's default tone is in the tone table" % id)
	assert_eq(str(UiEffects.REACTIVE["tint"]["default_tone"]), "DANGER")
	assert_eq(str(UiEffects.REACTIVE["pulse"]["default_tone"]), "ACCENT")
	assert_eq(str(UiEffects.REACTIVE["particles"]["default_tone"]), "SUCCESS")
	assert_eq(str(UiEffects.REACTIVE["edge_sweep"]["default_tone"]), "ACCENT")
	assert_eq(str(UiEffects.REACTIVE["smoke_puff"]["default_tone"]), "ACCENT")
	assert_eq(str(UiEffects.REACTIVE["corner_flare"]["default_tone"]), "WARNING")
	for tone in UiEffects.TONES:
		var label := str(UiEffects.TONE_LABELS.get(tone, ""))
		assert_false(label.is_empty(), "%s must carry a display label" % tone)
		assert_eq(label, label.capitalize(), "the tone label is title-case")

func test_sanitize_reactive_accepts_legacy_strings_and_normalizes_dicts():
	var clean := UiEffects.sanitize_reactive({
		"cat_command": "tint",
		"cargo_check": "particles",
		"build": {"shape": "edge_sweep", "tone": "WARNING"},
		"git_log": "blur",
		"bad_tone": {"shape": "pulse", "tone": "PURPLE"},
		"bad_shape": {"shape": "blur", "tone": "ACCENT"},
		"": "pulse",
		7: "pulse",
		"bad\u0007name": "pulse",
	})
	assert_eq(clean.size(), 3, "only valid shapes/tones survive")
	assert_eq(clean.get("cat_command", {}), {"shape": "tint", "tone": "DANGER"},
		"a legacy string becomes the shape with its default tone")
	assert_eq(clean.get("cargo_check", {}), {"shape": "particles", "tone": "SUCCESS"})
	assert_eq(clean.get("build", {}), {"shape": "edge_sweep", "tone": "WARNING"},
		"a dictionary keeps its shape and tone")
	assert_false(clean.has("git_log"), "an unknown legacy shape is dropped")
	assert_false(clean.has("bad_tone"), "an unknown tone is dropped")
	assert_false(clean.has("bad_shape"), "an unknown shape is dropped")
	assert_false(clean.has(""), "an empty concept name is not a rule")
	assert_false(clean.has("bad\u0007name"), "a control character is not a concept name")
	assert_eq(UiEffects.sanitize_reactive("nope"), {},
		"a non-dictionary store answers an empty map")

func test_sanitize_reactive_caps_the_table():
	var raw := {}
	for i in UiEffects.MAX_RULES + 4:
		raw["concept_%d" % i] = "pulse"
	var clean := UiEffects.sanitize_reactive(raw)
	assert_eq(clean.size(), UiEffects.MAX_RULES)
	assert_eq(clean.get("concept_0", {}), {"shape": "pulse", "tone": "ACCENT"})

func test_reactive_for_reads_the_stored_rule():
	SettingsManager.cfg_reactive_effects = {"cat_command": "tint"}
	assert_eq(UiEffects.reactive_for("cat_command"), {"shape": "tint", "tone": "DANGER"},
		"a legacy string normalizes on read")
	SettingsManager.cfg_reactive_effects = {"cat_command": {"shape": "pulse", "tone": "WARNING"}}
	assert_eq(UiEffects.reactive_for("cat_command"), {"shape": "pulse", "tone": "WARNING"})
	assert_eq(UiEffects.reactive_for("git_log"), {}, "an unmapped concept cues nothing")
	assert_eq(UiEffects.reactive_for(""), {}, "an empty name never looks up")
	SettingsManager.cfg_reactive_effects = {"cat_command": "blur"}
	assert_eq(UiEffects.reactive_for("cat_command"), {},
		"a stored shape outside the table never reaches a cue")
	SettingsManager.cfg_reactive_effects = {"cat_command": {"shape": "tint", "tone": "PURPLE"}}
	assert_eq(UiEffects.reactive_for("cat_command"), {},
		"a stored tone outside the table never reaches a cue")
	SettingsManager.cfg_reactive_effects = {"cat_command": {"shape": "tint", "tone": "DANGER"}}
	SettingsManager.cfg_reactive_effects_enabled = false
	assert_eq(UiEffects.reactive_for("cat_command"), {},
		"the reactive master Off gates every cue; the rule itself survives")
	SettingsManager.cfg_reactive_effects_enabled = true
	assert_eq(UiEffects.reactive_for("cat_command"), {"shape": "tint", "tone": "DANGER"},
		"on again fires without re-entering the rule")

func test_tone_color_reads_the_active_palette_and_falls_back_to_ink():
	for tone in UiEffects.TONES:
		assert_eq(UiEffects.tone_color(tone), UiPalette.active().color(tone),
			"%s reads the active palette token" % tone)
	assert_eq(UiEffects.tone_color("PURPLE"), UiPalette.active().TEXT,
		"an unknown tone paints no phantom colour")
