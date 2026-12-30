extends SceneTree
# Frame-cost harness for the terminal effect shaders (`UiEffects.AMBIENT`).
#
# One full-size ColorRect in an offscreen SubViewport, redrawn every measured
# frame. The run measures a plain rect first (the baseline), then the selected
# shader on the same rect, so one invocation prints both numbers the effect
# table records:
#
#   godot --path godot --disable-vsync -s res://tests/bench/effect_bench.gd
#
#   BENCH_EFFECT   crt|grain|vignette|aurora|smoke|fog|snow|rain|ember|dither|blueprint|none
#                                  (default crt; none prints the baseline only)
#   BENCH_SIZE     WxH              (default 3840x2160 - at 1080p the harness's
#                                    own frame floor can hide a cheap shader;
#                                    docs/content/docs/agents/testing.md, "A GPU
#                                    shader effect's cost is a frame time")
#   BENCH_FRAMES   measured frames  (default 120)
#   BENCH_WARMUP   warmup frames    (default 20)
#
# Look mode (`BENCH_LOOK=1`) is the visual counterpart for a shader tweak: no
# timing, one PNG per pinned phase on the dark ground, no full app:
#
#   BENCH_LOOK=1 BENCH_EFFECT=snow BENCH_PHASES=0,2.7,5.3,8.0 BENCH_OUT=/tmp/look \
#     godot --path godot --disable-vsync -s res://tests/bench/effect_bench.gd
#
#   BENCH_LOOK     1 renders the phase PNGs instead of timing frames
#   BENCH_PHASES   comma-separated phases (default 0,2.7,5.3,8.0, about one
#                  second of clock at PaneEffects.GRAIN_RATE 8); a static shader
#                  has no `phase` uniform and renders one `<effect>.png`
#   BENCH_OUT      absolute output directory for the PNGs (required)
#   BENCH_SIZE     look mode defaults to 1280x720 (timing still defaults to 4K)
#
# Look files are `<effect>-<phase>.png` (`snow-2.7.png`) and the shader receives
# the same Full uniforms PaneEffects sets: strength, accent (the dark palette),
# rows, quad_px, cell_px and phase, over the dark SURFACE ground.
#
# A real display driver is required for both modes; under `--headless` there is
# no redraw pass.
# The shaders are preloaded by path because a `-s` entry point compiles before
# the project's autoloads exist, and naming `UiEffects` would pull
# `SettingsManager` in and fail to load. These are the same files the table
# preloads; `test_ui_effects.gd` keeps the table and the pane schema aligned.

const SHADERS := {
	"crt": preload("res://shaders/effects/crt.gdshader"),
	"grain": preload("res://shaders/effects/grain.gdshader"),
	"vignette": preload("res://shaders/effects/vignette.gdshader"),
	"aurora": preload("res://shaders/effects/aurora.gdshader"),
	"smoke": preload("res://shaders/effects/smoke.gdshader"),
	"fog": preload("res://shaders/effects/fog.gdshader"),
	"snow": preload("res://shaders/effects/snow.gdshader"),
	"rain": preload("res://shaders/effects/rain.gdshader"),
	"ember": preload("res://shaders/effects/ember.gdshader"),
	"dither": preload("res://shaders/effects/dither.gdshader"),
	"blueprint": preload("res://shaders/effects/blueprint.gdshader"),
}
## A terminal ground, so the measurement is the shader the UI runs.
const GROUND := Color("#202128")
## The blueprint shader's default cell height and a normal 14 px terminal
## cell's height: PaneEffects derives `rows` and `cell_px` from the live cell.
const LOOK_CELL_PX := 18.0
## About one second of clock at PaneEffects.GRAIN_RATE (8).
const LOOK_PHASES_DEFAULT := "0,2.7,5.3,8.0"
const LOOK_DEFAULT_SIZE := Vector2i(1280, 720)

var _viewport: SubViewport
var _rect: ColorRect
var _look_rect: Control

func _initialize() -> void:
	_run()

func _run():
	var effect := OS.get_environment("BENCH_EFFECT")
	if effect == "":
		effect = "crt"
	if effect != "none" and not SHADERS.has(effect):
		push_error("effect_bench: unknown BENCH_EFFECT=%s (crt|grain|vignette|aurora|smoke|fog|snow|rain|ember|dither|blueprint|none)" % effect)
		quit(2)
		return
	if OS.get_environment("BENCH_LOOK") != "":
		if effect == "none":
			push_error("effect_bench: BENCH_LOOK=1 needs a shader, not BENCH_EFFECT=none")
			quit(2)
			return
		await _run_look(effect)
		return
	var size := _size_from_env(Vector2i(3840, 2160))
	var frames := _env_int("BENCH_FRAMES", 120)
	var warmup := _env_int("BENCH_WARMUP", 20)
	if frames == 0:
		# `_measure` sorts the samples and reads the median: a zero-frame run
		# would index an empty array instead of refusing (BUILD-191).
		push_error("effect_bench: BENCH_FRAMES must be at least 1 (got '%s')"
			% OS.get_environment("BENCH_FRAMES"))
		quit(2)
		return

	_viewport = SubViewport.new()
	_viewport.size = size
	_viewport.disable_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_viewport)
	_rect = ColorRect.new()
	_rect.color = GROUND
	_rect.size = Vector2(size)
	_viewport.add_child(_rect)
	await process_frame
	await RenderingServer.frame_post_draw

	var baseline_us := await _measure(warmup, frames)
	var effect_us := 0.0
	if effect != "none":
		var material := ShaderMaterial.new()
		material.shader = SHADERS[effect]
		material.set_shader_parameter("strength", 1.0)
		# Half the pane's cell height is the real cadence; a fixed 3 px period
		# keeps the bench independent of a font it does not load.
		material.set_shader_parameter("rows", float(size.y) / 3.0)
		material.set_shader_parameter("quad_px", Vector2(size))
		_rect.material = material
		effect_us = await _measure(warmup, frames)

	print("effect=%s size=%dx%d frames=%d baseline_us=%.0f effect_us=%.0f delta_us=%.0f" % [
		effect, size.x, size.y, frames, baseline_us, effect_us,
		maxf(effect_us - baseline_us, 0.0)])
	quit()

## Render one PNG per pinned phase on the dark ground, the look check after a
## shader tweak. The static path draws a ground-coloured ColorRect (shaders read
## `COLOR.rgb`), the animated path a TextureRect carrying the ground gradient
## (shaders read `texture(TEXTURE, UV)`), matching PaneEffects' two paths; each
## frame is read back after UPDATE_ONCE and converted to RGBA8 before save_png.
func _run_look(effect: String) -> void:
	if DisplayServer.get_name() == "headless":
		push_error("effect_bench: BENCH_LOOK needs a real display driver (frame_post_draw never fires headless)")
		quit(2)
		return
	var out_dir := OS.get_environment("BENCH_OUT")
	if out_dir == "" or not out_dir.is_absolute_path() \
			or out_dir.begins_with("res://") or out_dir.begins_with("user://"):
		push_error("effect_bench: BENCH_LOOK needs BENCH_OUT=<absolute directory> (got '%s')" % out_dir)
		quit(2)
		return
	var phases := _phases_from_env()
	if phases.is_empty():
		return
	var size := _size_from_env(LOOK_DEFAULT_SIZE)
	var err := DirAccess.make_dir_recursive_absolute(out_dir)
	if err != OK and err != ERR_ALREADY_EXISTS:
		push_error("effect_bench: cannot create %s (error %d)" % [out_dir, err])
		quit(2)
		return
	var shader: Shader = SHADERS[effect]
	var animated := _shader_has_phase(shader)
	if not animated:
		phases = [0.0]
	_viewport = SubViewport.new()
	_viewport.size = size
	_viewport.disable_3d = true
	_viewport.transparent_bg = false
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	root.add_child(_viewport)
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("strength", 1.0)
	material.set_shader_parameter("accent", UiPalette.dark().ACCENT)
	material.set_shader_parameter("quad_px", Vector2(size))
	material.set_shader_parameter("cell_px", LOOK_CELL_PX)
	material.set_shader_parameter("rows",
		maxf(1.0, float(size.y) / maxf(2.0, roundf(LOOK_CELL_PX / 6.0))))
	if animated:
		var ground_rect := TextureRect.new()
		ground_rect.texture = _look_ground()
		ground_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		ground_rect.stretch_mode = TextureRect.STRETCH_SCALE
		ground_rect.size = Vector2(size)
		ground_rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		ground_rect.material = material
		_viewport.add_child(ground_rect)
		_look_rect = ground_rect
	else:
		var color_rect := ColorRect.new()
		color_rect.color = GROUND
		color_rect.size = Vector2(size)
		color_rect.material = material
		_viewport.add_child(color_rect)
		_look_rect = color_rect
	await process_frame
	await RenderingServer.frame_post_draw
	for phase in phases:
		if animated:
			material.set_shader_parameter("phase", phase)
		_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		_look_rect.queue_redraw()
		await process_frame
		await RenderingServer.frame_post_draw
		var image: Image = _viewport.get_texture().get_image()
		if image == null:
			push_error("effect_bench: the look viewport produced no image")
			quit(2)
			return
		if image.get_format() != Image.FORMAT_RGBA8:
			image.convert(Image.FORMAT_RGBA8)
		var path := out_dir.path_join(
			"%s-%s.png" % [effect, _phase_tag(phase)] if animated else "%s.png" % effect)
		err = image.save_png(path)
		if err != OK:
			push_error("effect_bench: cannot write %s (error %d)" % [path, err])
			quit(2)
			return
		print("effect_bench: look effect=%s size=%dx%d phase=%s -> %s" % [
			effect, size.x, size.y, _phase_tag(phase), path])
	quit()

## The phases BENCH_PHASES names; refuses a non-float token rather than
## silently rendering the default set. Empty means the error was already raised.
func _phases_from_env() -> Array[float]:
	var raw := OS.get_environment("BENCH_PHASES")
	if raw.strip_edges() == "":
		raw = LOOK_PHASES_DEFAULT
	var phases: Array[float] = []
	for token in raw.split(","):
		var text := token.strip_edges()
		if not text.is_valid_float():
			push_error("effect_bench: BENCH_PHASES='%s' is not a comma-separated phase list" % raw)
			quit(2)
			return []
		phases.append(float(text))
	return phases

## Whether the shader declares an animated `phase` uniform; static entries
## render one frame instead of a duplicate per requested phase.
func _shader_has_phase(shader: Shader) -> bool:
	for info in shader.get_shader_uniform_list():
		if str(info.get("name", "")) == "phase":
			return true
	return false

## A short filename tag for a phase: 0, 2.7, 5.3, 8.
func _phase_tag(phase: float) -> String:
	var text := String.num(phase, 4)
	if text.contains("."):
		text = text.rstrip("0").rstrip(".")
	return "0" if text == "" or text == "-0" else text

## The flat dark ground as the animated buffer carries it: a one-pixel-wide
## GradientTexture2D with both stops equal, stretched over the quad.
func _look_ground() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, GROUND)
	gradient.set_color(1, GROUND)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = 1
	texture.height = 256
	texture.fill_from = Vector2(0.5, 0.0)
	texture.fill_to = Vector2(0.5, 1.0)
	return texture

## Median frame interval over `frames` after `warmup`, in microseconds. The
## rect is re-recorded every frame; the frame interval is what the compositor
## sees under `--disable-vsync`.
func _measure(warmup: int, frames: int) -> float:
	var samples := PackedFloat64Array()
	for i in warmup + frames:
		_rect.queue_redraw()
		var before := Time.get_ticks_usec()
		await RenderingServer.frame_post_draw
		if i >= warmup:
			samples.append(float(Time.get_ticks_usec() - before))
	var sorted := samples.duplicate()
	sorted.sort()
	return sorted[sorted.size() / 2]

func _size_from_env(fallback: Vector2i) -> Vector2i:
	var raw := OS.get_environment("BENCH_SIZE")
	if raw == "":
		return fallback
	var parts := raw.split("x")
	if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
		push_warning("effect_bench: BENCH_SIZE=%s is not WxH; using %dx%d" % [
			raw, fallback.x, fallback.y])
		return fallback
	return Vector2i(maxi(1, int(parts[0])), maxi(1, int(parts[1])))

func _env_int(name: String, fallback: int) -> int:
	var raw := OS.get_environment(name)
	if raw == "" or not raw.is_valid_int():
		return fallback
	return maxi(0, int(raw))
