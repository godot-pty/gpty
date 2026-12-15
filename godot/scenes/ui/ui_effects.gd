class_name UiEffects
extends RefCounted
## The closed terminal-effect table and the intensity policy behind it.
##
## A shader is code, so every path the app can run is a `preload` constant in
## this table - the `PaneTypes.ALL` rule applied to effects. A profile, a
## settings file or a plugin can carry an id from here and nothing else; an id
## this build does not know falls back to the default (or to no cue).
##
## Two halves: ambient effects paint a terminal pane's ground (and are off
## until the intensity moves), reactive cues answer a concept event with one
## short pane-local flash. Nothing here is cached: a settings save applies to
## the next paint without a restart, the way `UiMotion` reads its level.

const OFF := 0
const SUBTLE := 1
const FULL := 2
const LABELS := ["Off", "Subtle", "Full"]
const HINT := "Draws a GPU effect behind the terminal text, the sidebar ground, or both (Scope below). Off by default; text, selection and coloured cells stay opaque. A translucent window is the Appearance tab's Window opacity, not an effect."
## The shader's own amplitudes are its constants; the setting scales them.
const STRENGTH := {SUBTLE: 0.5, FULL: 1.0}

## Registry order is the picker order. `budget_ms_*` are the declared frame
## upper bounds: measured 2026-11-25 with `effect_bench.gd` on the RTX 5070 Ti
## at 1920x1080 and 3840x2160 on both renderers, every delta was at or under the
## harness's ~0.2 ms floor (raw deltas 0-26 us; the run is recorded in
## docs/content/docs/agents/testing.md, "Effect frame cost"). 0.05 is therefore
## the table's positive floor, not a claim the shader resolves below it.
## The 2026-12-11 weather polish re-measured on the same card: ember's second
## spark field put its 4K delta at 80 us against that floor, so its 4K budget
## declares 0.1 - the smoke precedent, a measured conservative cost above the
## floor re-declares the budget; above ~0.2 ms the shader simplifies instead.
## Snow's gust field was hoisted out of the per-layer path, keeping it at 33 us.
## A static effect declares 0: its layer is redrawn only when the pane changes,
## never per frame.
const AMBIENT_IDS := ["crt", "grain", "vignette", "aurora", "smoke", "fog", "snow", "rain", "ember", "dither", "blueprint"]
const DEFAULT_AMBIENT := "crt"
const AMBIENT := {
	"crt": {
		"label": "CRT scanlines",
		"shader": preload("res://shaders/effects/crt.gdshader"),
		"animated": false,
		"hz": 0,
		"budget_ms_1080p": 0.0,
		"budget_ms_4k": 0.0,
		"hint": "Scanlines, a phosphor mask and a vignette, drawn once per pane change.",
	},
	"grain": {
		"label": "Film grain",
		"shader": preload("res://shaders/effects/grain.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.05,
		"hint": "Animated film grain in a half-resolution buffer at 30 Hz.",
	},
	"vignette": {
		"label": "Vignette",
		"shader": preload("res://shaders/effects/vignette.gdshader"),
		"animated": false,
		"hz": 0,
		"budget_ms_1080p": 0.0,
		"budget_ms_4k": 0.0,
		"hint": "A soft edge falloff with a lifted centre, drawn once per pane change.",
	},
	"aurora": {
		"label": "Aurora",
		"shader": preload("res://shaders/effects/aurora.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.05,
		"hint": "Slow green-and-violet curtains with drifting rays, in a half-resolution buffer at 30 Hz.",
	},
	"smoke": {
		"label": "Atmospheric mist",
		"shader": preload("res://shaders/effects/smoke.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.2,
		"hint": "Domain-warped gradient-noise plumes rising and curling in a half-resolution buffer at 30 Hz, tinted by the active accent.",
	},
	"fog": {
		"label": "Rolling fog",
		"shader": preload("res://shaders/effects/fog.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.05,
		"hint": "Three slow haze layers drifting sideways and pooling at the bottom, in a half-resolution buffer at 30 Hz.",
	},
	"snow": {
		"label": "Snowfall",
		"shader": preload("res://shaders/effects/snow.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.05,
		"hint": "Three parallax layers of soft round flakes in mixed sizes, swaying on shared gusts, in a half-resolution buffer at 30 Hz.",
	},
	"rain": {
		"label": "Rainfall",
		"shader": preload("res://shaders/effects/rain.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.05,
		"hint": "Hair-thin streaks with bright heads falling in sparse columns at varying speeds, in a half-resolution buffer at 30 Hz.",
	},
	"ember": {
		"label": "Rising embers",
		"shader": preload("res://shaders/effects/ember.gdshader"),
		"animated": true,
		"hz": 30,
		"budget_ms_1080p": 0.05,
		"budget_ms_4k": 0.1,
		"hint": "Two fields of warm sparks in mixed sizes, flaring and cooling as they rise, in a half-resolution buffer at 30 Hz.",
	},
	"dither": {
		"label": "Ordered dither",
		"shader": preload("res://shaders/effects/dither.gdshader"),
		"animated": false,
		"hz": 0,
		"budget_ms_1080p": 0.0,
		"budget_ms_4k": 0.0,
		"hint": "A 4x4 ordered dither that breaks the ground into fine steps; drawn once per pane change.",
	},
	"blueprint": {
		"label": "Blueprint grid",
		"shader": preload("res://shaders/effects/blueprint.gdshader"),
		"animated": false,
		"hz": 0,
		"budget_ms_1080p": 0.0,
		"budget_ms_4k": 0.0,
		"hint": "A fine accent-tinted dot grid with paper grain, on the terminal's cell pitch; drawn once per pane change and legible in light mode.",
	},
}

## Reactive cues: a shape (how the pane answers) and a tone (the palette token
## it wears). The table owns the closed shape set and each shape's default
## tone; a rule picks any shape with any tone.
const TONES := ["ACCENT", "SUCCESS", "WARNING", "DANGER"]
const TONE_LABELS := {
	"ACCENT": "Accent",
	"SUCCESS": "Success",
	"WARNING": "Warning",
	"DANGER": "Danger",
}
const REACTIVE_IDS := ["tint", "pulse", "particles", "edge_sweep", "smoke_puff", "corner_flare"]
const MAX_RULES := 8
const MAX_CONCEPT_NAME := 64
const REACTIVE_HINT := "Cue a pane when one of its concepts matches: choose a shape and a tone. A pane cues at most three times a second."
const REACTIVE := {
	"tint": {
		"label": "Tint",
		"kind": "wash",
		"default_tone": "DANGER",
		"hint": "A wash over the pane in the chosen tone, fading out.",
	},
	"pulse": {
		"label": "Pulse",
		"kind": "pulse",
		"default_tone": "ACCENT",
		"hint": "A border pulse in the chosen tone.",
	},
	"particles": {
		"label": "Particles",
		"kind": "burst",
		"default_tone": "SUCCESS",
		"hint": "A short spark burst from the pane's lower edge.",
	},
	"edge_sweep": {
		"label": "Edge sweep",
		"kind": "sweep",
		"default_tone": "ACCENT",
		"hint": "A border segment sweeping once around the pane.",
	},
	"smoke_puff": {
		"label": "Smoke puff",
		"kind": "puff",
		"default_tone": "ACCENT",
		"hint": "A soft puff drifting up from the pane's lower edge.",
	},
	"corner_flare": {
		"label": "Corner flare",
		"kind": "flare",
		"default_tone": "WARNING",
		"hint": "A bloom in the pane's top-right corner, fading out.",
	},
}

## The stored intensity, clamped: a hand-edited file cannot make a level the
## pickers cannot show.
static func level() -> int:
	return clampi(SettingsManager.cfg_effect_intensity, OFF, FULL)

## What the shader's `strength` uniform gets at the current level (0 at Off).
static func strength() -> float:
	return float(STRENGTH.get(level(), 0.0))

## The ambient effect a pane should paint: the stored id when the table knows
## it, the default otherwise.
static func ambient_id() -> String:
	return sanitize_ambient(str(SettingsManager.cfg_effect))

static func sanitize_ambient(id: String) -> String:
	return id if AMBIENT.has(id) else DEFAULT_AMBIENT

static func ambient_label(id: String) -> String:
	if not AMBIENT.has(id):
		return id
	return str(AMBIENT[id]["label"])

## Which ground carries the ambient effect. Reactive cues are pane-local answers
## to a concept event and are not affected by this scope.
const SCOPE_PANES := 0
const SCOPE_BOTH := 1
const SCOPE_SIDEBAR := 2
const SCOPE_LABELS := ["Panes", "Panes and sidebar", "Sidebar only"]
const SCOPE_HINT := "Which ground carries the ambient effect. Reactive cues always fire on panes."
const SCOPE_PANES_EXCLUDED_HINT := "Sidebar only: terminal panes draw no ambient effect until the scope includes them."

static func scope() -> int:
	return clampi(SettingsManager.cfg_effect_scope, SCOPE_PANES, SCOPE_SIDEBAR)

static func panes_in_scope() -> bool:
	return scope() != SCOPE_SIDEBAR

static func sidebar_in_scope() -> bool:
	return scope() != SCOPE_PANES

## The id a pane's ground should paint: the stored effect only when panes are in
## scope, so "sidebar only" draws no global effect in a pane even when the pane's
## own settings name one.
static func pane_ambient_id() -> String:
	return ambient_id() if panes_in_scope() else ""

static func reactive_label(id: String) -> String:
	if not REACTIVE.has(id):
		return id
	return str(REACTIVE[id]["label"])

## One stored rule normalized to `{"shape", "tone"}`, or `{}`: a legacy string
## is a shape with its default tone, a dictionary must name a known shape and a
## known tone.
static func _normalize_reactive_rule(value) -> Dictionary:
	if value is String:
		var legacy := str(value)
		if not REACTIVE.has(legacy):
			return {}
		return {"shape": legacy, "tone": str(REACTIVE[legacy]["default_tone"])}
	if not (value is Dictionary):
		return {}
	var shape := str(value.get("shape", ""))
	var tone := str(value.get("tone", ""))
	if not REACTIVE.has(shape) or not TONES.has(tone):
		return {}
	return {"shape": shape, "tone": tone}

## The stored concept -> cue map, filtered to the closed vocabulary.
##
## The keys are user-authored concept names (never a path or code): a rule for a
## concept this build does not currently carry is kept, because a disabled
## concept or an uninstalled plugin can come back. Values outside the table are
## dropped, and the table is capped so a hand-edited file cannot grow the
## settings UI without bound.
static func sanitize_reactive(raw) -> Dictionary:
	var out := {}
	if not (raw is Dictionary):
		return out
	for key in raw:
		if not (key is String):
			continue
		var name: String = key
		if name.is_empty() or name.length() > MAX_CONCEPT_NAME:
			continue
		if _has_control_char(name):
			continue
		var rule := _normalize_reactive_rule(raw[key])
		if rule.is_empty():
			continue
		out[name] = rule
		if out.size() >= MAX_RULES:
			break
	return out

## The rule a concept event fires, or `{}` when no rule names it, the stored
## shape/tone is outside the table, or the Reactive-effects master is Off. The
## master's one runtime read: rules survive, firing stops.
static func reactive_for(concept_name: String) -> Dictionary:
	if concept_name == "" or not SettingsManager.cfg_reactive_effects_enabled:
		return {}
	return _normalize_reactive_rule(SettingsManager.cfg_reactive_effects.get(concept_name, null))

## A tone token's colour, read from the active palette at call time so an
## appearance switch reaches the next flash (never a class-body palette read).
static func tone_color(tone: String) -> Color:
	if not TONES.has(tone):
		return UiPalette.active().TEXT
	return UiPalette.active().color(tone)

## A soft radial sprite with a transparent edge: the shared particle/flare
## texture for reactive cues and the agent aura. Callers keep the texture they
## allocate; this builds one per owner, never per frame.
static func radial_texture(pixels: int) -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 1))
	gradient.set_color(1, Color(1, 1, 1, 0))
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.width = maxi(1, pixels)
	texture.height = maxi(1, pixels)
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	return texture

## The active scheme's accent, read at call time so a palette switch reaches
## the next frame (never a class-body palette read). Ambient shaders that carry
## a tint (`aurora`, `smoke`, `blueprint`) take it as their `accent` uniform;
## achromatic shaders ignore the stored parameter.
static func accent_color() -> Color:
	return UiPalette.active().color("ACCENT")

static func _has_control_char(text: String) -> bool:
	for i in text.length():
		if text.unicode_at(i) < 32 or text.unicode_at(i) == 127:
			return true
	return false
