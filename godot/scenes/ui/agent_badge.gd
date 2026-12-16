class_name AgentBadge
extends Control
## A terminal's agent-state badge: the display-only projection of the tiered
## AgentState tracker, drawn in the tile's title bar.
##
## Every state must be tellable apart with the hue removed - by a protan or
## deutan reader, in a monochrome screenshot, in a greyscale print - so the
## silhouette is the signal and the palette role only reinforces it. Three
## states draw a Phosphor glyph (`check-circle`, `x-circle`, `warning`: one
## closed ring with a mark, one with a cross, one triangle). `working` is
## **painted**, not a glyph: the font's available spinner shapes are thin arcs
## and dashes, and at badge size their partial pixel coverage faded the state
## to a smudge - measured on 0.8.0's release image at 11.7 ink pixels against
## 23.9-26.5 for the other three. A 2 px band reads as a ring at the same size
## and the moving notch carries the motion.
##
## Colour is read at draw time from `UiPalette.active()`, never cached: the
## palette switches at runtime.

## The badge's own footprint: the floor every icon-only control in the bar
## takes, so the badge matches the three buttons beside it.
const SIZE := Vector2(UiTokens.BUTTON_MIN_WIDTH, UiTokens.BUTTON_MIN_HEIGHT)

## The plate the badge paints behind its tint. The palette grades every state
## role against this surface; an opaque plate makes that the backdrop the user
## sees, independent of the user-chosen `cfg_title_bar_bg`.
const PLATE_ROLE := "SURFACE_RAISED"

## The ring `working` paints: the outer edge of a 1.75 px band on a 6 px
## radius, with one notch of RING_GAP radians so the band reads as a closed ring
## rather than an open arc. One turn takes WORKING_TURN. The stroke is 1.75
## rather than the 2 the mock used because at 2 px the band measured 67 ink
## pixels against 48-51 for the 16 px glyphs - bolder than its siblings instead
## of equal to them - and 1.75 lands within the glyphs' range while keeping the
## notch open.
const RING_RADIUS := 6.0
const RING_STROKE := 1.75
const RING_GAP := 1.75
const RING_START := -PI / 2.0
const WORKING_TURN := 0.9
const PULSE_HZ := 1.2
## How far the attention pulse grows the plate, in pixels. Small on purpose: it
## has to read as movement at 22x18 without pushing on the buttons beside it.
const PULSE_TRAVEL := 0.75

## Every visible state, in one table. `kind` names the silhouette (asserted
## distinct: four states, four shapes); `glyph` is the Phosphor codepoint for
## the drawn states and empty for `working`, whose silhouette is geometry;
## `role` is the palette token, resolved when the badge paints; `label` is both
## the hover tooltip and the accessible name - a screen reader gets the words,
## never a private-use codepoint. `idle` is absent on purpose: it hides the
## badge.
const STATES := {
	"completed": {"kind": "check", "glyph": Icons.CHECK_CIRCLE, "role": "SUCCESS", "label": "Completed"},
	"failed": {"kind": "cross", "glyph": Icons.X_CIRCLE, "role": "DANGER", "label": "Failed"},
	"needs-attention": {"kind": "warning", "glyph": Icons.WARNING, "role": "WARNING", "label": "Needs attention"},
	"working": {"kind": "ring", "glyph": "", "role": "ACCENT", "label": "Working"},
}

var _state := ""
var _phase := 0.0
## True while the application is behind another window (GUI-191).
var _backgrounded := false
var _plate := StyleBoxFlat.new()

func _init() -> void:
	# PASS, not IGNORE: the tooltip is the state's words, and Godot resolves a
	# tooltip only for the control under the pointer.
	mouse_filter = MOUSE_FILTER_PASS
	custom_minimum_size = SIZE
	_plate.corner_radius_top_left = UiTokens.RADIUS
	_plate.corner_radius_top_right = UiTokens.RADIUS
	_plate.corner_radius_bottom_left = UiTokens.RADIUS
	_plate.corner_radius_bottom_right = UiTokens.RADIUS
	_plate.anti_aliasing = true
	# A private-use glyph never reaches an assistive technology; the state's
	# words are the name, and `live` carries a change without focus.
	accessibility_live = A11y.LIVE_POLITE
	# Idle is the absence of a state, not a fifth silhouette: a badge nobody
	# declared anything to shows nothing.
	visible = false
	set_process(false)

## What this badge is showing, `""` while hidden.
func state() -> String:
	return _state

## A Motion change applies to the next frame, not the next restart: the badge
## is the one animated surface with no host telling it the setting moved.
func _ready() -> void:
	SettingsManager.settings_changed.connect(_refresh_animation)
	_refresh_animation()

## An animated state earns frames only while the Motion setting allows it and
## while the window is frontmost (GUI-191): Off keeps the phase-0 silhouette
## (the frame a capture pins), a backgrounded `show_state` keeps it too, and
## the clock restarts at focus-in.
func _refresh_animation() -> void:
	if not UiMotion.enabled():
		_phase = 0.0
	set_process(visible and animated(_state) and UiMotion.enabled()
		and not _backgrounded)
	queue_redraw()

## A state animates itself: `working` turns its notch, `needs-attention`
## pulses. The other three are static, so they cost no frames.
static func animated(state: String) -> bool:
	return state == "working" or state == "needs-attention"

## The ink of a state, always at full alpha.
##
## The RGB is the user's agent-state colour (`SettingsManager.agent_state_color`)
## and defaults to the palette role; its alpha caps only the animated pane aura,
## never the badge ink. With a user-picked colour the 4.5:1 plate guarantee is
## the user's choice too. `phase` is part of the signature because the animation
## used to fold it into the ink: `needs-attention` drew its triangle at
## `0.55 + 0.45 * sin(phase)`, which measured 2.2:1 (light) and 3.6:1 (dark)
## against the badge's own plate at phase 0 and lower in the trough - under the
## 4.5:1 `UiPalette.CONTRAST_PAIRS` floor the plate exists to guarantee.
## `WARNING` on `SURFACE_RAISED` is 8.40:1 dark and only 4.80:1 light, so *no*
## alpha below 1.0 survives the light set: the pulse cannot be an ink effect at
## all. It moves the plate instead (`plate_growth`), which is a motion cue with
## no contrast budget of its own.
static func tint(state: String, _phase: float) -> Color:
	var spec: Dictionary = STATES.get(state, {})
	if spec.is_empty():
		return Color.TRANSPARENT
	var colour: Color = SettingsManager.agent_state_color(state)
	return Color(colour.r, colour.g, colour.b, 1.0)

## How far the plate grows at an animation phase: 0 at phase 0 (the frame a
## capture pins and the frame the badge appears at) and `PULSE_TRAVEL` at the
## crest. The pulse is a scale, so the ink and the graded backdrop never move.
static func plate_growth(phase: float) -> float:
	return PULSE_TRAVEL * (0.5 - 0.5 * cos(phase * TAU * PULSE_HZ))

## The arc `working` paints for an animation phase, as (from, to) radians.
static func ring_angles(phase: float) -> Vector2:
	var from := RING_START + phase
	return Vector2(from, from + TAU - RING_GAP)

## The 22x18 plate centred in the badge's stretched (22x bar-height) box.
func plate_rect() -> Rect2:
	return Rect2((size - SIZE) * 0.5, SIZE)

## Show `state` from its first frame: the clock resets, so a badge that lights
## up always does so at the same silhouette.
func show_state(state: String) -> void:
	_state = state
	_phase = 0.0
	var spec: Dictionary = STATES.get(state, {})
	if spec.is_empty():
		visible = false
		tooltip_text = ""
		accessibility_name = ""
		set_process(false)
		queue_redraw()
		return
	visible = true
	tooltip_text = str(spec["label"])
	accessibility_name = str(spec["label"])
	_refresh_animation()
	queue_redraw()

func _process(delta: float) -> void:
	_phase += delta
	queue_redraw()

## A palette switch rebuilds the one `Theme` at the workspace root, which
## reaches this node as a theme change; the tint is read at draw time, so the
## change only needs a repaint.
func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		queue_redraw()
	# GUI-191: the application-focus notifications reach every node, so a
	# badge on a hidden workspace pauses with the rest.
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_backgrounded = true
		set_process(false)
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_backgrounded = false
		_refresh_animation()

func _draw() -> void:
	var spec: Dictionary = STATES.get(_state, {})
	if spec.is_empty():
		return
	_plate.bg_color = UiPalette.active().color(PLATE_ROLE)
	# The attention pulse is the plate's scale, never the ink's alpha (GUI-213).
	var plate := plate_rect()
	if _state == "needs-attention":
		plate = plate.grow(plate_growth(_phase))
	draw_style_box(_plate, plate)
	var colour := tint(_state, _phase)
	if str(spec["kind"]) == "ring":
		var span := ring_angles(_phase * TAU / WORKING_TURN)
		draw_arc(size * 0.5, RING_RADIUS, span.x, span.y, 24, colour, RING_STROKE, true)
		return
	_draw_glyph(str(spec["glyph"]), colour)

## Centre a Phosphor glyph in the box: the codepoint is an icon, so its ink box
## is the only thing to centre, not the font's line box.
func _draw_glyph(glyph: String, colour: Color) -> void:
	var font: Font = Icons.font_resource
	var ascent := font.get_ascent(UiTokens.FS_HEADING)
	var height := ascent + font.get_descent(UiTokens.FS_HEADING)
	var width := font.get_string_size(glyph, HORIZONTAL_ALIGNMENT_LEFT, -1,
		UiTokens.FS_HEADING).x
	draw_string(font, Vector2((size.x - width) * 0.5, (size.y - height) * 0.5 + ascent),
		glyph, HORIZONTAL_ALIGNMENT_LEFT, -1, UiTokens.FS_HEADING, colour)
