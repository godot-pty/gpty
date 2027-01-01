extends GutTest
# The per-pane effect host: the ground layer's place in the paint order, the
# default-background runs it leaves uncovered, the static material, the
# half-resolution buffer behind an animated effect, and (later in this file) the
# reactive cue's rate limit.
#
# The draw-layer half uses the same synthetic cache as `test_terminal_repaint.gd`
# and needs no PTY: the layer tree is what is asserted, not pixels. The visible
# half is `scripts/ui-capture`'s `effect-*` states.

class ProbePane:
	extends TerminalPane

var _probe: ProbePane

func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_reactive_effects = {}
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_probe = ProbePane.new()

func after_each():
	if _probe:
		if _probe._terminal:
			_probe._terminal.free()
		_probe.free()
	_probe = null
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_reactive_effects = {}
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	MockAutoloads.teardown()

## A synthetic packed cache: the layer order and the row-run decision do not
## need a PTY, and a literal cache is what makes the geometry assertable.
func _seed_cache(rows: int, cols: int) -> void:
	var line := "x".repeat(cols)
	var chars: Array = []
	var fg := PackedColorArray()
	var bg := PackedColorArray()
	var attrs := PackedInt32Array()
	for _r in rows:
		chars.append(line)
		for _c in cols:
			fg.append(Color.WHITE)
			bg.append(Color.BLACK)
			attrs.append(0)
	_probe._cell_w = 9.0
	_probe._cell_h = 18.0
	_probe.size = Vector2(200.0, 200.0)
	_probe._cell_cache = {
		"is_full": true, "rows": rows, "cols": cols,
		"chars": chars, "fg": fg, "bg": bg, "attrs": attrs,
	}

func _apply(effect: String, intensity: int) -> void:
	_probe.apply_settings({"effect": effect, "effect_intensity": intensity})
	_probe._repaint_all()

func test_an_active_effect_adds_one_ground_layer_below_every_band():
	_seed_cache(4, 10)
	_apply("crt", UiEffects.FULL)
	assert_not_null(_probe._effect_layer, "an active effect owns a layer")
	assert_eq(_probe._effect_layer.get_index(), 0, "the effect paints first: it is the ground")
	for i in 4:
		assert_eq(_probe._row_backgrounds[i].get_index(), 1 + i,
			"background bands paint above the effect, in row order")
		assert_eq(_probe._row_texts[i].get_index(), 5 + i,
			"every text band paints above every background")
	assert_eq(_probe._overlay.get_index(), 9, "the overlay paints above the bands")

func test_no_effect_layer_exists_while_the_intensity_is_off():
	_seed_cache(4, 10)
	_probe._repaint_all()
	assert_null(_probe._effect_layer, "Off owns no layer")
	for i in 4:
		assert_eq(_probe._row_backgrounds[i].get_index(), i)
		assert_eq(_probe._row_texts[i].get_index(), 4 + i)
	assert_eq(_probe._overlay.get_index(), 8, "the unshifted order the repaint tests pin")

func test_a_default_background_run_is_skipped_only_while_a_backdrop_owns_the_ground():
	_seed_cache(2, 4)
	_probe._repaint_all()
	assert_false(_probe._backdrop_covers_background(_probe._ground),
		"with no effect the ground run is still painted by the band")
	assert_false(_probe._backdrop_covers_background(Color.RED))

	_apply("crt", UiEffects.SUBTLE)
	assert_true(_probe._backdrop_covers_background(_probe._ground),
		"the effect layer is the ground, so its run must stay uncovered")
	assert_false(_probe._backdrop_covers_background(Color.RED),
		"a coloured cell still paints its own rect over the effect")

	_apply("crt", UiEffects.OFF)
	assert_false(_probe._backdrop_covers_background(_probe._ground),
		"turning it off returns the run to the band")

func test_the_static_effect_carries_its_shader_on_the_layer():
	_seed_cache(2, 4)
	_apply("crt", UiEffects.FULL)
	var material := _probe._effect_layer.material as ShaderMaterial
	assert_not_null(material, "the static path carries a material on its own layer")
	assert_eq(material.shader, UiEffects.AMBIENT["crt"]["shader"],
		"the layer runs the table's shader")
	assert_eq(_probe._effect_layer.texture_filter, CanvasItem.TEXTURE_FILTER_LINEAR,
		"a static effect draws its own colour, not a buffer texture")

func test_the_animated_effect_renders_into_a_half_resolution_buffer():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	assert_true(_probe._effects.uses_buffer(), "grain is the animated half")
	assert_null(_probe._effect_layer.material,
		"the animated path draws a buffer, not a static rect")
	_probe._effects._sync_buffer_size(Vector2(400.0, 300.0))
	var buffer: SubViewport = _probe._effects._buffer
	assert_not_null(buffer)
	assert_eq(buffer.size, Vector2i(200, 150), "the buffer is half the pane")
	assert_eq(buffer.render_target_update_mode, SubViewport.UPDATE_ONCE,
		"one frame per tick, not every frame")
	assert_eq(_probe._effect_layer.texture_filter, CanvasItem.TEXTURE_FILTER_NEAREST,
		"the half-res texture is sampled without smoothing")

func test_a_pin_renders_one_buffer_frame_and_stops_the_clock():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	_probe._effects.pin(true)
	assert_true(_probe._effects._pinned, "the capture frozen the clock")
	assert_eq(_probe._effects._phase, 0.0, "the pinned frame is phase 0")
	assert_eq(_probe._effects._buffer.render_target_update_mode, SubViewport.UPDATE_ONCE,
		"the pinned frame is still rendered once")
	assert_true(_probe._effects._timer.is_stopped(), "the pinned clock does not tick")

func test_pinning_the_effects_emits_a_backdrop_frame():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	var emits := [0]
	_probe._effects.backdrop_frame.connect(func(): emits[0] += 1)
	_probe.pin_effects()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_gt(emits[0], 0, "pin() must emit the settle frame the other writers emit")

func test_turning_the_effect_off_frees_the_layer_and_the_buffer():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	assert_not_null(_probe._effects._buffer)
	_apply("grain", UiEffects.OFF)
	assert_null(_probe._effect_layer, "the layer is gone")
	assert_false(_probe._effects.wants_backdrop(), "no ground is claimed")
	assert_null(_probe._effects._buffer, "the buffer is freed")

func test_the_accent_uniform_reaches_both_paths():
	_seed_cache(2, 4)
	_apply("crt", UiEffects.FULL)
	assert_eq(_probe._effects._static_material.get_shader_parameter("accent"),
		UiPalette.active().ACCENT, "the static material carries the live accent")
	assert_not_null(_probe._effects._static_material.get_shader_parameter("cell_px"),
		"the static path carries the dot pitch GUI-200's blueprint reads")
	_apply("aurora", UiEffects.FULL)
	assert_eq(_probe._effects._animated_material.get_shader_parameter("accent"),
		UiPalette.active().ACCENT, "the animated material carries the live accent")

func test_every_animated_entry_renders_into_the_half_res_buffer():
	_seed_cache(2, 4)
	for id in UiEffects.AMBIENT_IDS:
		var entry: Dictionary = UiEffects.AMBIENT[id]
		_apply(id, UiEffects.FULL)
		assert_eq(_probe._effects.uses_buffer(), bool(entry["animated"]),
			"%s takes the buffer path iff it is animated" % id)
		if bool(entry["animated"]):
			_probe._effects._sync_buffer_size(Vector2(400.0, 300.0))
			assert_eq(_probe._effects._buffer.size, Vector2i(200, 150),
				"%s renders at half resolution" % id)
		_apply(id, UiEffects.OFF)


# ── The gradient backdrop under an effect (GUI-186) ────────────────────

## The pane's two stops are the ground the host paints. Under Flat both stops
## are the exact background; under Gradient the top is the scheme background
## moved 6 % toward white (dark) or black (light). The push runs from every
## full repaint, so a direct `backdrop` write reaches the host like a settings
## broadcast does - the capture driver's `_pin_backdrops` relies on that.
func test_gradient_stops_reach_the_static_ground():
	_seed_cache(2, 4)
	_apply("crt", UiEffects.FULL)
	_probe.apply_settings({"backdrop": SettingsManager.BACKDROP_GRADIENT})
	assert_eq(_probe._effects._ground, _probe._ground,
		"the exact background stays the bottom stop")
	assert_eq(_probe._effects._ground_top, UiTokens.backdrop_stop(_probe._ground),
		"the top stop is the scheme background moved toward white/black")
	assert_not_null(_probe._effect_layer, "the gradient owns a ground layer")
	assert_true(_probe._effects.wants_backdrop(), "and claims the backdrop")

func test_gradient_stops_reach_the_buffer_texture():
	_seed_cache(2, 4)
	_apply("aurora", UiEffects.FULL)
	_probe.apply_settings({"backdrop": SettingsManager.BACKDROP_GRADIENT})
	var rect := _probe._effects._buffer_rect
	var tex := rect.texture as GradientTexture2D
	assert_not_null(tex, "the animated buffer's ground is a gradient texture")
	assert_eq(tex.gradient.get_color(0), UiTokens.backdrop_stop(_probe._ground),
		"the first stop is the gradient's top")
	assert_eq(tex.gradient.get_color(1), _probe._ground,
		"the second stop is the exact background")
	assert_eq(tex.width, 1, "one column, stretched by the rect")
	assert_eq(tex.height, 256, "256 rows of ramp at half resolution")

## A stopped clock must still show a ground change: the buffer only renders on
## request and the layer only re-blits on backdrop_frame (GUI-248).
func test_set_ground_requests_a_frame_while_the_clock_is_stopped():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	var effects = _probe._effects
	effects.pin(true)
	assert_true(effects._timer.is_stopped(), "the pinned clock is stopped")
	var emits := [0]
	effects.backdrop_frame.connect(func(): emits[0] += 1)
	effects._buffer.render_target_update_mode = SubViewport.UPDATE_DISABLED
	effects.set_ground(Color(0.2, 0.1, 0.0), Color(0.05, 0.02, 0.0))
	assert_gt(emits[0], 0, "a ground change emits the frame the host re-blits")
	assert_eq(effects._buffer.render_target_update_mode, SubViewport.UPDATE_ONCE,
		"and asks the buffer for one fresh frame")
	var tex := effects._buffer_rect.texture as GradientTexture2D
	assert_eq(tex.gradient.get_color(0), Color(0.2, 0.1, 0.0))
	assert_eq(tex.gradient.get_color(1), Color(0.05, 0.02, 0.0))

## The palette recipe: Motion Off stops the clock, then the pane's ground moves
## in a full repaint; the stopped buffer still gets its frame request (GUI-248).
func test_a_ground_change_under_motion_off_still_requests_a_frame():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.settings_changed.emit()
	var effects = _probe._effects
	assert_true(effects._timer.is_stopped(), "Motion Off stops the clock")
	var emits := [0]
	effects.backdrop_frame.connect(func(): emits[0] += 1)
	effects._buffer.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_probe._ground = Color(0.12, 0.14, 0.16)
	_probe._repaint_all()
	assert_gt(emits[0], 0, "the repaint's set_ground emits the re-blit frame")
	assert_eq(effects._buffer.render_target_update_mode, SubViewport.UPDATE_ONCE)
	SettingsManager.cfg_motion = UiMotion.SUBTLE

## The palette/accent path: paint() carries the live accent onto the animated
## material, so a moved accent must also request the buffer frame (GUI-248).
func test_an_accent_change_requests_a_frame_while_the_clock_is_stopped():
	_seed_cache(2, 4)
	var prior := UiPalette.mode()
	_apply("aurora", UiEffects.FULL)
	await _mount_probe()
	var effects = _probe._effects
	effects.pin(true)
	var emits := [0]
	var modes: Array = []
	effects.backdrop_frame.connect(func():
		emits[0] += 1
		modes.append(effects._buffer.render_target_update_mode))
	effects._buffer.render_target_update_mode = SubViewport.UPDATE_DISABLED
	UiPalette.use(
		UiPalette.MODE_LIGHT if prior == UiPalette.MODE_DARK else UiPalette.MODE_DARK)
	_probe._repaint_all()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(effects._animated_material.get_shader_parameter("accent"),
		UiPalette.active().ACCENT, "paint carries the live accent")
	assert_gt(emits[0], 0, "the changed accent emits the re-blit frame")
	assert_true(modes.has(SubViewport.UPDATE_ONCE),
		"and asks the buffer for one fresh frame")
	var before: int = int(emits[0])
	effects._buffer.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_probe._repaint_all()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(emits[0], before, "an unchanged accent asks for no frame")
	UiPalette.use(prior)

func test_flat_under_an_effect_paints_the_exact_background():
	_seed_cache(2, 4)
	_apply("crt", UiEffects.FULL)
	assert_eq(_probe._effects._ground_top, _probe._effects._ground,
		"under Flat both stops are the background")
	assert_eq(_probe._effects._ground, _probe._ground,
		"and it is the pane's exact ground")

func test_gradient_alone_owns_the_ground_layer():
	_seed_cache(2, 4)
	_probe.apply_settings({"backdrop": SettingsManager.BACKDROP_GRADIENT})
	assert_not_null(_probe._effect_layer, "the gradient alone owns a layer")
	assert_null(_probe._effect_layer.material,
		"with no effect the layer carries no material")
	assert_true(_probe._effects.wants_backdrop(), "the backdrop is claimed")
	_probe.apply_settings({"backdrop": SettingsManager.BACKDROP_FLAT})
	assert_null(_probe._effect_layer, "back to Flat the layer is freed")
	assert_false(_probe._effects.wants_backdrop(), "and nothing claims the ground")

## Mount the probe so `is_visible_in_tree()` is true. Its size stays zero, so
## no shell is spawned for a cue test; the effect host anchors itself to it.
func _mount_probe() -> void:
	add_child(_probe)
	await get_tree().process_frame

func test_a_cue_is_rate_limited_to_three_a_second():
	await _mount_probe()
	_probe._ensure_effects()
	var effects = _probe._effects
	assert_true(effects.flash_at("tint", "DANGER", 0), "the first start is accepted")
	assert_false(effects.flash_at("tint", "DANGER", 100), "inside the 334 ms window")
	assert_false(effects.flash_at("tint", "DANGER", 200), "still inside it")
	assert_true(effects.flash_at("tint", "DANGER", 400), "the window has passed")

func test_a_hidden_pane_never_cues():
	await _mount_probe()
	_probe._ensure_effects()
	_probe.hide()
	assert_false(_probe._effects.flash_at("tint", "DANGER", 0),
		"a hidden pane draws nothing")
	assert_eq(_probe._effects._last_flash_ms, -1,
		"and consumes no part of the rate window")
	_probe.show()

func test_an_unknown_cue_shape_or_tone_is_refused():
	await _mount_probe()
	_probe._ensure_effects()
	assert_false(_probe._effects.flash_at("blur", "DANGER", 1000))
	assert_false(_probe._effects.flash_at("tint", "PURPLE", 1000))
	assert_eq(_probe._effects._last_flash_ms, -1,
		"a refused cue consumes no part of the rate window")

func test_tone_color_reads_each_palette_tone():
	assert_eq(UiEffects.tone_color("DANGER"), UiPalette.active().DANGER)
	assert_eq(UiEffects.tone_color("ACCENT"), UiPalette.active().ACCENT)
	assert_eq(UiEffects.tone_color("SUCCESS"), UiPalette.active().SUCCESS)
	assert_eq(UiEffects.tone_color("WARNING"), UiPalette.active().WARNING)
	assert_eq(UiEffects.tone_color("PURPLE"), UiPalette.active().TEXT,
		"an unknown tone falls back to the ink")

func test_pinning_each_cue_shape_draws_its_final_frame():
	await _mount_probe()
	_probe._ensure_effects()
	var effects = _probe._effects
	effects.pin_cue("tint", "DANGER")
	assert_eq(effects._cue_kind, "wash")
	assert_eq(effects._cue_tone, "DANGER")
	assert_almost_eq(effects._cue_alpha, PaneEffects.TINT_PEAK_ALPHA, 0.001)
	assert_eq(effects._pulse_alpha, 0.0)
	effects.pin_cue("pulse", "ACCENT")
	assert_eq(effects._cue_kind, "pulse")
	assert_almost_eq(effects._pulse_alpha, PaneEffects.PULSE_PEAK_ALPHA, 0.001)
	assert_eq(effects._cue_alpha, 0.0)
	effects.pin_cue("particles", "SUCCESS")
	assert_eq(effects._cue_kind, "burst")
	assert_not_null(effects._particles)
	if effects._particles != null:
		assert_eq(effects._particles.color, UiPalette.active().SUCCESS)
	effects.pin_cue("edge_sweep", "ACCENT", 0.6)
	assert_eq(effects._cue_kind, "sweep")
	assert_true(effects._sweep_active)
	assert_almost_eq(effects._sweep_phase, 0.6, 0.001)
	effects.pin_cue("smoke_puff", "SUCCESS")
	assert_eq(effects._cue_kind, "puff")
	assert_not_null(effects._smoke_particles)
	if effects._smoke_particles != null:
		assert_eq(effects._smoke_particles.color, UiPalette.active().SUCCESS)
	effects.pin_cue("corner_flare", "WARNING")
	assert_eq(effects._cue_kind, "flare")
	assert_not_null(effects._flare_texture)
	assert_almost_eq(effects._flare_alpha, 0.65, 0.001,
		"the default 0.35 phase fades the flare to 0.65")

func test_particles_are_a_fixed_preallocated_burst():
	await _mount_probe()
	_probe._ensure_effects()
	assert_null(_probe._effects._particles, "the pool is created on first use")
	assert_true(_probe._effects.flash_at("particles", "WARNING", 1000))
	var pool: CPUParticles2D = _probe._effects._particles
	assert_not_null(pool)
	if pool == null:
		return
	assert_eq(pool.amount, PaneEffects.PARTICLES_AMOUNT, "the cap is the amount")
	assert_true(pool.one_shot, "a burst, not a stream")
	assert_true(pool.emitting, "the burst started")
	assert_eq(pool.color, UiPalette.active().WARNING,
		"the tone is applied at flash time, not pool creation")
	assert_null(pool.material, "the default material is normal blend; nothing adds")

func test_edge_sweep_turns_once_in_420_ms():
	await _mount_probe()
	_probe._ensure_effects()
	assert_eq(PaneEffects.EDGE_SWEEP_MS, 420.0)
	assert_true(_probe._effects.flash_at("edge_sweep", "ACCENT", 1000))
	assert_eq(_probe._effects._cue_kind, "sweep")
	assert_true(_probe._effects._sweep_active)
	assert_not_null(_probe._effects._cue_tween)

func test_smoke_puff_is_a_twelve_particle_upward_pool():
	await _mount_probe()
	_probe._ensure_effects()
	assert_null(_probe._effects._smoke_particles, "the pool is created on first use")
	assert_true(_probe._effects.flash_at("smoke_puff", "SUCCESS", 1000))
	var pool: CPUParticles2D = _probe._effects._smoke_particles
	assert_not_null(pool)
	if pool == null:
		return
	assert_eq(pool.amount, 12)
	assert_almost_eq(pool.lifetime, 1.2, 0.001)
	assert_true(pool.one_shot)
	assert_true(pool.direction.y < 0.0, "the puffs drift up")
	assert_eq(pool.color, UiPalette.active().SUCCESS,
		"the tone is applied at flash time")

func test_pinning_a_cue_stops_the_live_particle_pools():
	await _mount_probe()
	_probe._ensure_effects()
	var effects = _probe._effects
	assert_true(effects.flash_at("particles", "SUCCESS", 1000))
	effects.pin_cue("tint", "DANGER")
	if effects._particles != null:
		assert_false(effects._particles.emitting, "the pin stops the live spark pool")
		assert_false(effects._particles.visible, "and hides it under the static frame")
	assert_true(effects.flash_at("smoke_puff", "ACCENT", 2000))
	effects.pin_cue("tint", "DANGER")
	if effects._smoke_particles != null:
		assert_false(effects._smoke_particles.emitting, "the pin stops the live smoke pool")
		assert_false(effects._smoke_particles.visible)
	assert_true(effects.flash_at("particles", "SUCCESS", 3000))
	if effects._particles != null:
		assert_true(effects._particles.visible, "a later live flash re-arms the pool")

func test_corner_flare_is_a_48px_radial_bloom():
	await _mount_probe()
	_probe._ensure_effects()
	_probe._effects.pin_cue("corner_flare", "WARNING", 0.0)
	assert_eq(PaneEffects.CORNER_FLARE_SIZE, 48.0)
	var texture: GradientTexture2D = _probe._effects._flare_texture
	assert_not_null(texture, "the bloom texture is built for the frame")
	if texture != null:
		assert_eq(texture.width, 48)
		assert_eq(texture.height, 48)
		assert_eq(texture.fill, GradientTexture2D.FILL_RADIAL)
	assert_almost_eq(_probe._effects._flare_alpha, 1.0, 0.001)


# ── Agent aura (GUI-202) ───────────────────────────────────────────────

func test_a_picked_aura_colour_alpha_caps_the_breath():
	assert_almost_eq(TerminalPane.capped_aura_alpha(0.43, Color(1, 0, 0, 1.0)),
		0.43, 0.0001, "an opaque pick keeps the computed breath")
	assert_almost_eq(TerminalPane.capped_aura_alpha(0.43, Color(1, 0, 0, 0.2)),
		0.2, 0.0001, "a translucent pick caps it")
	assert_almost_eq(TerminalPane.capped_aura_alpha(0.43, Color(1, 0, 0, 0.0)),
		0.0, 0.0001, "a transparent pick hides the aura")

func test_every_aura_gate_stops_the_clock():
	assert_true(_probe._aura_gate(true, true, "working", true, true, false),
		"all gates open allows the aura clock")
	assert_false(_probe._aura_gate(false, true, "working", true, true, false),
		"the setting off")
	assert_false(_probe._aura_gate(true, false, "working", true, true, false),
		"Motion off")
	assert_false(_probe._aura_gate(true, true, "completed", true, true, false),
		"an inactive badge state")
	assert_false(_probe._aura_gate(true, true, "working", false, true, false),
		"a hidden pane")
	assert_true(_probe._aura_gate(true, true, "working", true, true, false),
		"a focused pane still shows its aura")
	assert_false(_probe._aura_gate(true, true, "working", true, false, false),
		"an unfocused window")
	assert_false(_probe._aura_gate(true, true, "working", true, true, true),
		"a minimized window")
	assert_true(_probe._aura_gate(true, true, "needs-attention", true, true, false))
	_probe._aura_pinned = false
	_probe._aura_phase = 0.5
	_probe._aura_accum = 0.02
	_probe._advance_aura(0.01, false)
	assert_eq(_probe._aura_phase, 0.0, "a closed gate resets the phase")
	assert_eq(_probe._aura_accum, 0.0, "and the accumulator")

func test_aura_clock_accumulates_at_thirty_hz_and_resets():
	_probe._aura_pinned = false
	_probe._aura_phase = 0.0
	_probe._aura_accum = 0.0
	_probe._advance_aura(1.0 / 30.0, true)
	assert_almost_eq(_probe._aura_phase, 1.0 / 30.0, 0.0001)
	assert_almost_eq(_probe._aura_accum, 0.0, 0.0001,
		"one period is consumed by the redraw")
	_probe._advance_aura(1.0 / 60.0, true)
	assert_almost_eq(_probe._aura_phase, 1.0 / 20.0, 0.0001)
	assert_almost_eq(_probe._aura_accum, 1.0 / 60.0, 0.0001)
	_probe._advance_aura(1.0 / 60.0, true)
	assert_almost_eq(_probe._aura_accum, 0.0, 0.0001,
		"two half-periods accumulate into one 30 Hz step")

func test_aura_off_and_inactive_states_draw_nothing():
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_probe._badge_state = "working"
	_probe.pin_agent_aura(0.5)
	assert_true(_probe._aura_visible(), "an active pinned aura draws")
	SettingsManager.cfg_agent_aura = false
	assert_false(_probe._aura_visible(), "the setting Off draws nothing")
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_motion = UiMotion.OFF
	assert_false(_probe._aura_visible(), "Motion Off draws nothing")
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_probe._badge_state = "completed"
	assert_false(_probe._aura_visible(), "a static badge state draws no aura")
	_probe._badge_state = "idle"
	assert_false(_probe._aura_visible(), "idle draws no aura")
	_probe._badge_state = "needs-attention"
	assert_true(_probe._aura_visible())

func test_hiding_resets_the_aura_phase():
	await _mount_probe()
	_probe._aura_pinned = false
	_probe._aura_phase = 0.5
	_probe._aura_accum = 0.02
	_probe.hide()
	_probe._badge_state = "working"
	assert_false(_probe._aura_allowed(), "a hidden pane allows no aura redraw")
	assert_eq(_probe._aura_phase, 0.0, "hiding resets the phase")
	assert_eq(_probe._aura_accum, 0.0, "and the accumulator")
	_probe.show()
	_probe._badge_state = "working"
	_probe.pin_agent_aura(0.5)
	_probe.hide()
	assert_almost_eq(_probe._aura_phase, 0.5, 0.0001,
		"a pinned capture frame keeps its phase across visibility changes")
	_probe.show()

func test_aura_pin_freezes_the_ring_edge_and_keeps_the_focus_seam_free():
	_probe._focus_pinned = false
	_probe._app_focused = true
	_probe._focus_alpha = 0.7
	_probe._badge_state = "working"
	_probe.pin_agent_aura(0.25)
	assert_false(_probe._focus_pinned, "pinning the aura does not take the focus pin")
	assert_almost_eq(_probe._aura_focus_presence(), 0.0, 0.0001,
		"a pinned aura ignores the live focus sweep")
	_probe.pin_focus_sweep(0.5)
	assert_almost_eq(_probe._aura_focus_presence(), 0.5, 0.0001,
		"a caller's focus pin still sets the ring edge")
	_probe._app_focused = false

func test_pin_agent_aura_freezes_a_deterministic_phase():
	_probe._badge_state = "working"
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_probe.pin_agent_aura(0.25)
	assert_true(_probe._aura_pinned)
	assert_almost_eq(_probe._aura_phase, 0.25, 0.0001)
	assert_false(_probe._aura_allowed(), "a pinned aura stops the live clock")
	_probe._advance_aura(0.1, true)
	assert_almost_eq(_probe._aura_phase, 0.25, 0.0001, "the phase stays pinned")
	assert_almost_eq(_probe._aura_border_alpha("working", 0.0), 0.25, 0.0001)
	assert_almost_eq(_probe._aura_border_alpha("working", 0.5), 0.43, 0.0001)
	assert_almost_eq(_probe._aura_border_alpha("needs-attention", 0.0), 0.45, 0.0001)
	assert_almost_eq(_probe._aura_border_alpha("needs-attention", 1.0 / 4.8), 0.8, 0.0001)
	_probe._badge_state = "needs-attention"
	_probe.pin_agent_aura(0.2083)
	assert_not_null(_probe._aura_flare_texture,
		"attention pins the corner flare texture")
	if _probe._aura_flare_texture != null:
		assert_eq(_probe._aura_flare_texture.width, 24)
		assert_eq(_probe._aura_flare_texture.height, 24)
		assert_eq(_probe._aura_flare_texture.fill, GradientTexture2D.FILL_RADIAL)

# ── The Motion setting ─────────────────────────────────────────────────

## Motion Off is a promise about the screen, not the next restart: the animated
## field stops at the frame a capture pins, and the next save starts it again.
func test_motion_off_stops_the_animated_clock():
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	_probe._effects._sync_clock()
	assert_false(_probe._effects._timer.is_stopped(), "grain advances while motion is on")

	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.settings_changed.emit()
	assert_true(_probe._effects._timer.is_stopped(), "Off stops the clock")
	assert_eq(_probe._effects._phase, 0.0, "at the pinned phase")
	assert_eq(_probe._effects._buffer.render_target_update_mode, SubViewport.UPDATE_ONCE,
		"and renders that one frame")

	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.settings_changed.emit()
	assert_false(_probe._effects._timer.is_stopped(), "turning it back on restarts it")

## Hidden/minimized/Off: a hidden pane holds no animated clock either, and
## Motion Off keeps it stopped when the pane comes back (GUI-209).
func test_a_hidden_pane_with_motion_off_keeps_the_animated_clock_stopped():
	_seed_cache(2, 4)
	_apply("smoke", UiEffects.FULL)
	await _mount_probe()
	_probe._effects._sync_clock()
	assert_false(_probe._effects._timer.is_stopped(), "the clock runs while visible")
	_probe.hide()
	assert_true(_probe._effects._timer.is_stopped(), "hiding the pane stops the clock")
	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.settings_changed.emit()
	_probe.show()
	assert_true(_probe._effects._timer.is_stopped(),
		"showing it under Motion Off leaves the clock stopped")
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.settings_changed.emit()
	assert_false(_probe._effects._timer.is_stopped(), "visible and in motion restarts it")

## A cue at Off keeps its state perceivable without motion: one still border in
## the cue's own tone for its hold, no fade and no particle burst.
func test_a_cue_at_motion_off_is_a_still_border():
	await _mount_probe()
	_probe._ensure_effects()
	SettingsManager.cfg_motion = UiMotion.OFF
	assert_true(_probe._effects.flash_at("tint", "WARNING", 1000))
	assert_almost_eq(_probe._effects._still_alpha, PaneEffects.PULSE_PEAK_ALPHA, 0.001)
	assert_eq(_probe._effects._cue_alpha, 0.0, "no tint fade")
	assert_eq(_probe._effects._cue_tone, "WARNING", "the border wears the cue's tone")
	assert_true(_probe._effects.flash_at("particles", "SUCCESS", 2000),
		"the rate window has passed")
	assert_null(_probe._effects._particles, "no burst at Off")
	await wait_seconds(0.55)
	assert_eq(_probe._effects._still_alpha, 0.0, "the still border clears after its hold")
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func test_a_cue_at_motion_off_keeps_the_rate_limit():
	await _mount_probe()
	_probe._ensure_effects()
	SettingsManager.cfg_motion = UiMotion.OFF
	assert_true(_probe._effects.flash_at("pulse", "ACCENT", 0))
	assert_false(_probe._effects.flash_at("pulse", "ACCENT", 100),
		"inside the 334 ms window")
	assert_true(_probe._effects.flash_at("pulse", "ACCENT", 400), "the window has passed")
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func test_application_focus_out_stops_the_clock_and_in_restarts_it():
	# GUI-191: an idle window behind another earns no shader wakeups, and a
	# settings save while backgrounded must not restart the clock.
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	_probe._effects._sync_clock()
	assert_false(_probe._effects._timer.is_stopped(), "grain advances in the foreground")

	_probe._effects.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_true(_probe._effects._timer.is_stopped(), "focus-out stops the clock")
	SettingsManager.settings_changed.emit()
	assert_true(_probe._effects._timer.is_stopped(),
		"a save cannot restart the clock while backgrounded")
	_probe._effects.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	assert_false(_probe._effects._timer.is_stopped(), "focus-in restarts it")

func test_a_pinned_effect_buffer_survives_a_focus_steal():
	# GUI-236 audit: PaneEffects never writes UPDATE_DISABLED; its focus gate
	# only stops the clock, so a pinned capture buffer keeps its one-shot
	# request through a desktop focus steal and the clock does not restart
	# while pinned.
	_seed_cache(2, 4)
	_apply("grain", UiEffects.FULL)
	await _mount_probe()
	_probe._effects.pin(true)
	_probe._effects.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_true(_probe._effects._backgrounded, "focus-out records the background")
	assert_eq(_probe._effects._buffer.render_target_update_mode, SubViewport.UPDATE_ONCE,
		"the pinned buffer keeps its one-shot frame request, never UPDATE_DISABLED")
	assert_true(_probe._effects._timer.is_stopped(), "the pinned clock stays stopped")
	_probe._effects.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	assert_true(_probe._effects._timer.is_stopped(),
		"focus-in cannot restart a pinned clock")
	_probe._effects.pin(false)
	assert_false(_probe._effects._timer.is_stopped(),
		"unpinning in the foreground restarts the clock")
