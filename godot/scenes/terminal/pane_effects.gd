class_name PaneEffects
extends Control
## The per-pane effect host: the ambient GPU effect behind a terminal's text
## (and, in the reactive half, one short cue above it).
##
## The terminal paints one full-pane rect from its own `Layer.EFFECT` and asks
## this node how: a static effect carries a `ShaderMaterial` on that layer, and
## an animated one renders in a half-resolution `SubViewport` at its table's
## rate, which the layer draws as a texture. The ground under the effect is the
## pane's two backdrop stops: the static path draws them as one
## per-vertex-coloured quad (the shaders read `COLOR`), the animated path
## carries them as the buffer's ground texture (GUI-186). `UiEffects` owns the
## closed table; this class owns the nodes and the clock.
##
## A Control rather than a RefCounted because the reactive cue draws above the
## text bands: this node is the pane's last child and its `_draw` carries the
## tint and the pulse. It never takes input or focus.
##
## Nothing is allocated per frame: the shader is evaluated on the GPU, the
## static path is redrawn only when the pane changes, and the animated path
## ticks once per `1 / hz` from a Timer. A hidden pane stops the clock.

## The per-pane flash ceiling: three starts in any second (WCAG's flash rule).
const FLASH_MIN_INTERVAL_MS := 334
## How fast the grain's noise field advances, independent of frame rate.
const GRAIN_RATE := 8.0
## Half resolution: the row's declared budget for a `TIME`-driven effect.
const BUFFER_SHRINK := 0.5
## A cue's amplitudes and timing. The tint is a wash, never a full-screen
## flash; the pulse is a border, so it never covers text; particles and the
## smoke puff are fixed-count pools anchored at the lower edge.
const TINT_PEAK_ALPHA := 0.16
const PULSE_PEAK_ALPHA := 0.9
const CUE_TINT_IN_MS := 80
const CUE_TINT_HOLD_MS := 240
const CUE_TINT_OUT_MS := 400
const CUE_PULSE_MS := 500
## Motion Off draws a cue as a still border in its own tone for this long: the
## state stays perceivable without a fade or a particle burst.
const CUE_STILL_MS := 400
const PARTICLES_AMOUNT := 48
## edge_sweep: a 2 px border segment makes one full turn in 420 ms.
const EDGE_SWEEP_MS := 420.0
const EDGE_SWEEP_WIDTH := 2.0
const EDGE_SWEEP_SPAN := 0.16
## smoke_puff: 12 soft radial particles drifting up for 1.2 s.
const SMOKE_PUFF_AMOUNT := 12
const SMOKE_PUFF_MS := 1200.0
## corner_flare: a 48x48 radial bloom at the top-right fading out.
const CORNER_FLARE_SIZE := 48.0
const CORNER_FLARE_MS := 500.0

## A new buffer frame is ready; the pane queues its effect layer.
signal backdrop_frame

var _ambient_id := ""
var _intensity := 0
var _ground: Color = Color(0, 0, 0)
var _ground_top: Color = Color(0, 0, 0)
var _gradient_backdrop := false
var _cell_height: float = 0.0
var _static_material: ShaderMaterial = null
var _animated_material: ShaderMaterial = null
var _buffer: SubViewport = null
var _buffer_rect: TextureRect = null
var _timer: Timer = null
## True while the application is behind another window (GUI-191): the animated
## clock earns no wakeups, and a settings change cannot restart it.
var _backgrounded := false
var _phase := 0.0
var _pinned := false
## The accent the animated material last rendered; a change asks for a frame.
var _buffer_accent: Color = Color(0, 0, 0, 0)
var _configured_key := ""
var _cue_shape := ""
var _cue_tone := ""
var _cue_kind := ""
var _cue_phase := 0.0
var _cue_alpha := 0.0
var _pulse_alpha := 0.0
var _still_alpha := 0.0
var _sweep_phase := 0.0
var _sweep_active := false
var _flare_alpha := 0.0
var _cue_pinned := false
var _last_flash_ms := -1
var _cue_tween: Tween = null
var _particles: CPUParticles2D = null
var _smoke_particles: CPUParticles2D = null
var _flare_texture: GradientTexture2D = null
var _sweep_points := PackedVector2Array()

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	visibility_changed.connect(_sync_clock)
	resized.connect(_place_cue_pools)
	SettingsManager.settings_changed.connect(_on_settings_changed)
	_sync_clock()

## Apply the ambient effect the pane's settings name. A repeated call is free:
## the key covers both the id and the intensity. Intensity 0 (Off) frees the
## material and the buffer, so a pane with no effect owns nothing extra.
func configure(id: String, intensity: int) -> void:
	var key := "%s:%d" % [id, intensity]
	if key == _configured_key:
		return
	_configured_key = key
	var wanted := UiEffects.AMBIENT.has(id) and intensity > UiEffects.OFF
	_ambient_id = id if wanted else ""
	_intensity = intensity
	_clear_backdrop()
	if _ambient_id == "":
		return
	var entry: Dictionary = UiEffects.AMBIENT[_ambient_id]
	var shader: Shader = entry["shader"]
	if bool(entry["animated"]):
		_build_buffer(shader, int(entry["hz"]))
	else:
		_static_material = ShaderMaterial.new()
		_static_material.shader = shader
		_static_material.set_shader_parameter("strength", _strength())
		_static_material.set_shader_parameter("accent", UiEffects.accent_color())
		_static_material.set_shader_parameter("cell_px", maxf(6.0, _cell_height))
	_sync_clock()

func wants_backdrop() -> bool:
	return _ambient_id != "" or _gradient_backdrop

func uses_buffer() -> bool:
	return _animated_material != null

## The material the pane's effect layer carries on the static path; null when
## the animated path draws the buffer texture instead.
func layer_material() -> ShaderMaterial:
	return _static_material

## The shader the current effect runs: the static material's, else the buffer's,
## else null at Off. A test/capture seam: the animated material lives on the
## buffer's ground rect, not on this node, so `layer_material()` alone cannot
## name it.
func active_shader() -> Shader:
	if _animated_material != null:
		return _animated_material.shader
	if _static_material != null:
		return _static_material.shader
	return null

func set_backdrop_gradient(enabled: bool) -> void:
	_gradient_backdrop = enabled

## The ground's two stops: `top` the gradient's upper stop (the scheme
## background itself under Flat), `bottom` the exact background. A repeated
## call with the same pair is free; the buffer's gradient texture follows and
## a changed ground asks for the frame that carries it (GUI-248).
func set_ground(top: Color, bottom: Color) -> void:
	if top == _ground_top and bottom == _ground:
		return
	_ground_top = top
	_ground = bottom
	if _buffer_rect != null:
		var gradient: Gradient = _buffer_rect.texture.gradient
		gradient.set_color(0, top)
		gradient.set_color(1, bottom)
		_request_buffer_frame()

func set_cell_height(height: float) -> void:
	_cell_height = height

## One full-pane effect quad. Called from the pane's effect layer's `_draw`, so
## the layer is the only item carrying the draw command (a material on the grid
## itself would run per band and per glyph run).
func paint(item: CanvasItem, pane_size: Vector2) -> void:
	if _ambient_id == "":
		if _gradient_backdrop:
			_paint_ground(item, pane_size)
		return
	if _animated_material != null:
		_sync_buffer_size(pane_size)
		_animated_material.set_shader_parameter("strength", _strength())
		_animated_material.set_shader_parameter("phase", _phase)
		var accent := UiEffects.accent_color()
		_animated_material.set_shader_parameter("accent", accent)
		if accent != _buffer_accent:
			_buffer_accent = accent
			_request_buffer_frame()
		if _buffer != null:
			item.draw_texture_rect(_buffer.get_texture(), Rect2(Vector2.ZERO, pane_size), false)
		return
	if _static_material == null:
		return
	_static_material.set_shader_parameter("strength", _strength())
	_static_material.set_shader_parameter("rows", _rows_for(pane_size))
	_static_material.set_shader_parameter("quad_px", pane_size)
	# Re-read at paint time so a palette switch or a font-size change reaches
	# the next draw without a reconfigure (GUI-200).
	_static_material.set_shader_parameter("accent", UiEffects.accent_color())
	_static_material.set_shader_parameter("cell_px", maxf(6.0, _cell_height))
	_paint_ground(item, pane_size)

## The ground quad: the exact background when the two stops match (Flat under
## an effect), otherwise one per-vertex-coloured quad the GPU interpolates -
## the same vertex order and colours the pane's gradient used to draw.
func _paint_ground(item: CanvasItem, pane_size: Vector2) -> void:
	if _ground_top == _ground:
		item.draw_rect(Rect2(Vector2.ZERO, pane_size), _ground)
		return
	item.draw_polygon(
		PackedVector2Array([
			Vector2(0.0, 0.0), Vector2(pane_size.x, 0.0),
			pane_size, Vector2(0.0, pane_size.y)]),
		PackedColorArray([_ground_top, _ground_top, _ground, _ground]))

## The cue layer above the grid: wash, border pulse, edge sweep, corner flare
## and the Motion-Off still border. The tone is read at draw time, so an
## appearance switch reaches the next flash.
func _draw() -> void:
	var pinned_pool := _cue_pinned and (_cue_kind == "burst" or _cue_kind == "puff")
	if _cue_alpha <= 0.0 and _pulse_alpha <= 0.0 and not _sweep_active \
			and _flare_alpha <= 0.0 and _still_alpha <= 0.0 and not pinned_pool:
		return
	var tone: Color = UiEffects.tone_color(_cue_tone)
	if _cue_alpha > 0.0:
		draw_rect(Rect2(Vector2.ZERO, size), Color(tone, _cue_alpha))
	if _pulse_alpha > 0.0:
		draw_rect(Rect2(Vector2(1, 1), size - Vector2(2, 2)),
			Color(tone, _pulse_alpha), false, 2.0)
	if _sweep_active:
		_draw_edge_sweep(tone)
	if _flare_alpha > 0.0:
		_draw_corner_flare(tone)
	# The Motion-off cue: one still border in the cue's own tone.
	if _still_alpha > 0.0:
		draw_rect(Rect2(Vector2(1, 1), size - Vector2(2, 2)),
			Color(tone, _still_alpha), false, 2.0)
	if _cue_pinned and _cue_kind == "burst":
		_draw_pinned_burst(tone)
	elif _cue_pinned and _cue_kind == "puff":
		_draw_pinned_puff(tone)

## One point on the pane border at `phase` (0-1 around the perimeter).
func _border_point(phase: float) -> Vector2:
	var inset := EDGE_SWEEP_WIDTH * 0.5
	var w := maxf(1.0, size.x - EDGE_SWEEP_WIDTH)
	var h := maxf(1.0, size.y - EDGE_SWEEP_WIDTH)
	var p := fposmod(phase, 1.0)
	if p < 0.25:
		return Vector2(inset + w * p / 0.25, inset)
	if p < 0.5:
		return Vector2(inset + w, inset + h * (p - 0.25) / 0.25)
	if p < 0.75:
		return Vector2(inset + w * (1.0 - (p - 0.5) / 0.25), inset + h)
	return Vector2(inset, inset + h * (1.0 - (p - 0.75) / 0.25))

func _draw_edge_sweep(tone: Color) -> void:
	if _sweep_points.size() != 9:
		_sweep_points.resize(9)
	for i in 9:
		_sweep_points[i] = _border_point(_sweep_phase - EDGE_SWEEP_SPAN
			+ EDGE_SWEEP_SPAN * float(i) / 8.0)
	draw_polyline(_sweep_points, tone, EDGE_SWEEP_WIDTH)

func _ensure_flare_texture() -> void:
	if _flare_texture == null:
		_flare_texture = UiEffects.radial_texture(int(CORNER_FLARE_SIZE))

func _draw_corner_flare(tone: Color) -> void:
	_ensure_flare_texture()
	draw_texture_rect(_flare_texture,
		Rect2(size.x - CORNER_FLARE_SIZE, 0.0, CORNER_FLARE_SIZE, CORNER_FLARE_SIZE),
		false, Color(tone, _flare_alpha))

func _draw_pinned_burst(tone: Color) -> void:
	if _particles == null or _particles.texture == null:
		return
	var origin := Vector2(size.x * 0.5, size.y - 4.0)
	var t := clampf(_cue_phase, 0.0, 1.0)
	for i in PARTICLES_AMOUNT:
		var angle := float(i) * 2.3999632
		var radius := 16.0 + 72.0 * float(i) / float(PARTICLES_AMOUNT)
		var pos := origin + Vector2(
			cos(angle) * radius * 0.8,
			-absf(sin(angle)) * radius * 0.45 - 40.0 * t)
		draw_texture_rect(_particles.texture,
			Rect2(pos - Vector2(3, 3), Vector2(6, 6)), false, Color(tone, 0.85))

func _draw_pinned_puff(tone: Color) -> void:
	if _smoke_particles == null or _smoke_particles.texture == null:
		return
	var origin := Vector2(size.x * 0.5, size.y - 4.0)
	var t := clampf(_cue_phase, 0.0, 1.0)
	for i in SMOKE_PUFF_AMOUNT:
		var frac := float(i) / float(SMOKE_PUFF_AMOUNT)
		var x := sin(float(i) * 1.7) * 28.0 * (0.4 + frac * 0.6)
		var rise := 20.0 + 80.0 * frac + 60.0 * t
		var pos := origin - Vector2(x, rise)
		var s := 14.0 + 10.0 * frac
		draw_texture_rect(_smoke_particles.texture,
			Rect2(pos - Vector2(s, s) * 0.5, Vector2(s, s)),
			false, Color(tone, 0.35 * (1.0 - 0.5 * t)))

## Freeze (or resume) the animated clock for a capture: a pinned grain renders
## one deterministic frame and stops, so two runs of a state are identical.
func pin(pinned: bool) -> void:
	_pinned = pinned
	_phase = 0.0
	if _animated_material != null:
		_animated_material.set_shader_parameter("phase", 0.0)
	_sync_clock()
	_request_buffer_frame()

func _strength() -> float:
	return float(UiEffects.STRENGTH.get(_intensity, 0.0))

## Scanline periods across the quad: derived from the terminal's own cell
## height, so the pattern tracks the type size and never the window size.
func _rows_for(pane_size: Vector2) -> float:
	var period := maxf(2.0, roundf(_cell_height / 6.0))
	return maxf(1.0, pane_size.y / period)

func _sync_buffer_size(pane_size: Vector2) -> void:
	if _buffer == null:
		return
	var wanted := Vector2i(
		maxi(1, int(pane_size.x * BUFFER_SHRINK)),
		maxi(1, int(pane_size.y * BUFFER_SHRINK)))
	if _buffer.size != wanted:
		_buffer.size = wanted
		if _buffer_rect != null:
			_buffer_rect.size = Vector2(wanted)

## Whether the animated clock is wanted at all: Motion Off freezes the field at
## phase 0 (the frame a capture pins), so the pane keeps a static texture.
func _clock_wanted() -> bool:
	return _animated_material != null and not _pinned and UiMotion.enabled() \
		and not _backgrounded

func _notification(what: int) -> void:
	# GUI-191: the engine's application-focus notifications reach every node,
	# so hidden workspaces and panes need no walk from the workspace.
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_backgrounded = true
		if _timer != null:
			_timer.stop()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_backgrounded = false
		_sync_clock()

func _sync_clock() -> void:
	if _timer == null:
		return
	var run := _clock_wanted() and is_visible_in_tree()
	if run and _timer.is_stopped():
		_timer.start()
	elif not run and not _timer.is_stopped():
		_timer.stop()

## A Motion change reaches the clock without a restart: Off stops it, resets
## the field to phase 0 and renders that one frame, exactly as `pin` does.
func _on_settings_changed() -> void:
	if not UiMotion.enabled() and not _pinned:
		_phase = 0.0
		if _animated_material != null:
			_animated_material.set_shader_parameter("phase", 0.0)
		_request_buffer_frame()
	_sync_clock()

func _tick() -> void:
	_phase = fmod(Time.get_ticks_msec() / 1000.0 * GRAIN_RATE, 1000.0)
	if _animated_material != null:
		_animated_material.set_shader_parameter("phase", _phase)
	_request_buffer_frame()

## One buffer frame is wanted: ask the SubViewport for it and tell the host to
## re-blit. The clock, pin, Motion Off and a stopped-clock ground or accent
## change all go through this request (GUI-248).
func _request_buffer_frame() -> void:
	if _buffer != null:
		_buffer.render_target_update_mode = SubViewport.UPDATE_ONCE
	backdrop_frame.emit()

func _build_buffer(shader: Shader, hz: int) -> void:
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("strength", _strength())
	_buffer_accent = UiEffects.accent_color()
	material.set_shader_parameter("accent", _buffer_accent)
	_animated_material = material
	_buffer = SubViewport.new()
	_buffer.name = "EffectBuffer"
	_buffer.disable_3d = true
	_buffer.transparent_bg = false
	_buffer.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(_buffer)
	_buffer_rect = TextureRect.new()
	_buffer_rect.name = "Ground"
	_buffer_rect.texture = _ground_texture()
	_buffer_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_buffer_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_buffer_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	_buffer_rect.material = material
	_buffer.add_child(_buffer_rect)
	_timer = Timer.new()
	_timer.name = "EffectClock"
	_timer.wait_time = 1.0 / maxf(1.0, float(hz))
	_timer.timeout.connect(_tick)
	add_child(_timer)

func _clear_backdrop() -> void:
	if _timer != null:
		_timer.stop()
		remove_child(_timer)
		_timer.free()
		_timer = null
	if _buffer != null:
		remove_child(_buffer)
		_buffer.free()
		_buffer = null
		_buffer_rect = null
	_animated_material = null
	_static_material = null
	_buffer_accent = Color(0, 0, 0, 0)

## Fire a reactive cue on a visible pane: a shape in a palette tone. One start
## per pane per `FLASH_MIN_INTERVAL_MS`, the WCAG ceiling of three a second; a
## trigger inside the window is dropped rather than queued, so a repeatedly
## failing command cannot strobe.
func flash(shape: String, tone: String) -> bool:
	return flash_at(shape, tone, Time.get_ticks_msec())

## The test seam: the caller supplies the clock. A hidden pane (its workspace
## not on screen) consumes no window and starts no tween.
func flash_at(shape: String, tone: String, now_ms: int) -> bool:
	if not UiEffects.REACTIVE.has(shape) or not UiEffects.TONES.has(tone):
		return false
	if not is_visible_in_tree():
		return false
	if _last_flash_ms >= 0 and now_ms - _last_flash_ms < FLASH_MIN_INTERVAL_MS:
		return false
	_last_flash_ms = now_ms
	_start_cue(shape, tone)
	return true

## Draw a cue's final frame without a tween, for a capture, at `phase` (0-1).
func pin_cue(shape: String, tone: String, phase := 0.35) -> void:
	if not UiEffects.REACTIVE.has(shape) or not UiEffects.TONES.has(tone):
		return
	if _cue_tween != null and _cue_tween.is_valid():
		_cue_tween.kill()
	_cue_tween = null
	_cue_pinned = true
	_cue_shape = shape
	_cue_tone = tone
	_cue_kind = str(UiEffects.REACTIVE[shape]["kind"])
	_cue_phase = clampf(float(phase), 0.0, 1.0)
	_cue_alpha = 0.0
	_pulse_alpha = 0.0
	_still_alpha = 0.0
	_sweep_active = false
	_sweep_phase = 0.0
	_flare_alpha = 0.0
	# A pinned frame owns the cue look: stop the live pools so they cannot
	# animate over or below the static fallback.
	if _particles != null:
		_particles.emitting = false
		_particles.visible = false
	if _smoke_particles != null:
		_smoke_particles.emitting = false
		_smoke_particles.visible = false
	match _cue_kind:
		"wash":
			_cue_alpha = TINT_PEAK_ALPHA
		"pulse":
			_pulse_alpha = PULSE_PEAK_ALPHA
		"burst":
			_ensure_particles()
			if _particles != null:
				_particles.color = UiEffects.tone_color(tone)
		"sweep":
			_sweep_active = true
			_sweep_phase = _cue_phase
		"puff":
			_ensure_smoke_particles()
			if _smoke_particles != null:
				_smoke_particles.color = UiEffects.tone_color(tone)
		"flare":
			_ensure_flare_texture()
			_flare_alpha = 1.0 - _cue_phase
	queue_redraw()

func _start_cue(shape: String, tone: String) -> void:
	if _cue_tween != null and _cue_tween.is_valid():
		_cue_tween.kill()
	_cue_tween = null
	_cue_pinned = false
	_cue_shape = shape
	_cue_tone = tone
	_cue_kind = str(UiEffects.REACTIVE[shape]["kind"])
	_cue_phase = 0.0
	_cue_alpha = 0.0
	_pulse_alpha = 0.0
	_still_alpha = 0.0
	_sweep_active = false
	_sweep_phase = 0.0
	_flare_alpha = 0.0
	# Motion Off keeps the cue perceivable as one still border in the cue's own
	# tone for its hold: no fade, no burst, and the rate limit above still
	# applies. The border is chrome, never ink, so text stays opaque.
	if not UiMotion.enabled():
		_still_alpha = PULSE_PEAK_ALPHA
		_cue_tween = create_tween()
		_cue_tween.tween_interval(float(CUE_STILL_MS) / 1000.0)
		_cue_tween.tween_callback(_clear_still)
		queue_redraw()
		return
	match _cue_kind:
		"wash":
			_cue_tween = create_tween()
			_cue_tween.tween_method(_set_cue_alpha, 0.0, TINT_PEAK_ALPHA,
				float(CUE_TINT_IN_MS) / 1000.0)
			_cue_tween.tween_interval(float(CUE_TINT_HOLD_MS) / 1000.0)
			_cue_tween.tween_method(_set_cue_alpha, TINT_PEAK_ALPHA, 0.0,
				float(CUE_TINT_OUT_MS) / 1000.0)
		"pulse":
			_cue_tween = create_tween()
			_cue_tween.tween_method(_set_pulse_alpha, PULSE_PEAK_ALPHA, 0.0,
				float(CUE_PULSE_MS) / 1000.0)
		"burst":
			_ensure_particles()
			if _particles != null:
				_particles.visible = true
				_particles.color = UiEffects.tone_color(tone)
				_particles.restart()
		"sweep":
			_sweep_active = true
			_cue_tween = create_tween()
			_cue_tween.tween_method(_set_sweep_phase, 0.0, 1.0,
				EDGE_SWEEP_MS / 1000.0)
			_cue_tween.tween_callback(_clear_sweep)
		"puff":
			_ensure_smoke_particles()
			if _smoke_particles != null:
				_smoke_particles.visible = true
				_smoke_particles.color = UiEffects.tone_color(tone)
				_smoke_particles.restart()
		"flare":
			_flare_alpha = 1.0
			_cue_tween = create_tween()
			_cue_tween.tween_method(_set_flare_alpha, 1.0, 0.0,
				CORNER_FLARE_MS / 1000.0)
	queue_redraw()

func _clear_still() -> void:
	_still_alpha = 0.0
	_cue_tween = null
	queue_redraw()

func _clear_sweep() -> void:
	_sweep_active = false
	_sweep_phase = 0.0
	_cue_tween = null
	queue_redraw()

func _set_cue_alpha(value: float) -> void:
	_cue_alpha = value
	queue_redraw()

func _set_pulse_alpha(value: float) -> void:
	_pulse_alpha = value
	queue_redraw()

func _set_sweep_phase(value: float) -> void:
	_sweep_phase = value
	queue_redraw()

func _set_flare_alpha(value: float) -> void:
	_flare_alpha = value
	queue_redraw()

## The particle pool is created once and re-emitted: `amount` is fixed, so a
## burst allocates no particles, and the normal blend keeps the sparks matter
## rather than light (nothing here adds). Its colour is set at flash time, so a
## rule's tone reaches the next burst.
func _ensure_particles() -> void:
	if _particles != null:
		return
	_particles = CPUParticles2D.new()
	_particles.name = "CueParticles"
	_particles.amount = PARTICLES_AMOUNT
	_particles.one_shot = true
	_particles.emitting = false
	_particles.explosiveness = 1.0
	_particles.lifetime = 0.9
	_particles.spread = 60.0
	_particles.direction = Vector2(0, -1)
	_particles.initial_velocity_min = 60.0
	_particles.initial_velocity_max = 160.0
	_particles.gravity = Vector2(0, 220)
	_particles.scale_amount_min = 1.5
	_particles.scale_amount_max = 3.0
	_particles.texture = UiEffects.radial_texture(8)
	add_child(_particles)
	_place_cue_pools()

## The smoke pool: twelve soft radial puffs drifting up for 1.2 s, created once
## and re-emitted; its colour is set at flash time.
func _ensure_smoke_particles() -> void:
	if _smoke_particles != null:
		return
	_smoke_particles = CPUParticles2D.new()
	_smoke_particles.name = "CueSmoke"
	_smoke_particles.amount = SMOKE_PUFF_AMOUNT
	_smoke_particles.one_shot = true
	_smoke_particles.emitting = false
	_smoke_particles.explosiveness = 0.35
	_smoke_particles.lifetime = SMOKE_PUFF_MS / 1000.0
	_smoke_particles.spread = 25.0
	_smoke_particles.direction = Vector2(0, -1)
	_smoke_particles.initial_velocity_min = 18.0
	_smoke_particles.initial_velocity_max = 48.0
	_smoke_particles.gravity = Vector2(0, -12)
	_smoke_particles.scale_amount_min = 1.5
	_smoke_particles.scale_amount_max = 2.8
	_smoke_particles.texture = UiEffects.radial_texture(24)
	add_child(_smoke_particles)
	_place_cue_pools()

func _place_cue_pools() -> void:
	var origin := Vector2(size.x * 0.5, size.y - 4.0)
	if _particles != null:
		_particles.position = origin
	if _smoke_particles != null:
		_smoke_particles.position = origin

## The buffer's ground: a one-column gradient of the pane's two stops, 256 px
## tall so the interpolated ramp is smooth at the buffer's half resolution.
func _ground_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, _ground_top)
	gradient.set_color(1, _ground)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 1
	texture.height = 256
	texture.fill_from = Vector2(0.5, 0.0)
	texture.fill_to = Vector2(0.5, 1.0)
	return texture
