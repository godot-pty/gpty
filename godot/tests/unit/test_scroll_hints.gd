extends GutTest
# ScrollHints' edge shadow (GUI-207): drawn only when the pane opts in and the
# side's chevron is shown, scaled by the chevron's ramp alpha. Headless cannot
# judge paint, so a probe records the per-edge draw inputs and the tests pin the
# gating and the ramp the shadow follows.

class ShadowProbe:
	extends ScrollHints
	var calls: Array = []
	func _draw_edge(shadow: Color, ramp_alpha: float, top: bool) -> void:
		calls.append([top, ramp_alpha])

func _probe() -> ShadowProbe:
	var p := ShadowProbe.new()
	p.size = Vector2(200, 100)
	p.top_button = Button.new()
	p.bottom_button = Button.new()
	add_child_autofree(p)
	return p

func test_the_shadow_is_off_by_default():
	var p := _probe()
	assert_false(p.edge_shadow, "a pane opts in explicitly; the default is off")
	p.top_button.visible = true
	p.bottom_button.visible = true
	p._draw()
	assert_eq(p.calls.size(), 0, "no shadow without the opt-in")

func test_the_shadow_draws_only_the_visible_sides():
	var p := _probe()
	p.set_edge_shadow(true)
	assert_true(p.edge_shadow)
	p.top_button.visible = true
	p.bottom_button.visible = false
	p.top_button.modulate.a = 1.0
	p._draw()
	assert_eq(p.calls, [[true, 1.0]], "only the visible top edge draws")
	p.calls.clear()
	p.top_button.visible = false
	p.bottom_button.visible = true
	p.bottom_button.modulate.a = 1.0
	p._draw()
	assert_eq(p.calls, [[false, 1.0]], "only the visible bottom edge draws")

func test_the_shadow_follows_the_chevron_ramp():
	var p := _probe()
	p.set_edge_shadow(true)
	p.top_button.visible = true
	p.bottom_button.visible = false
	p.top_button.modulate.a = 0.0
	p._draw()
	assert_eq(p.calls.size(), 1)
	assert_almost_eq(p.calls[0][1], 0.0, 0.001,
		"a faded chevron passes zero alpha, so the base draws no shadow")

func test_the_shadow_fades_out_with_the_dismissing_chevron():
	# `_shown` flips false when the dismiss starts, while the chevron stays
	# visible until the UiMotion ramp ends: the edge follows the ramp, not the
	# target flag.
	var p := _probe()
	p.set_edge_shadow(true)
	p.top_button.visible = true
	p.bottom_button.visible = false
	p._shown = {"top": false, "bottom": false}
	p.top_button.modulate.a = 0.5
	p._draw()
	assert_eq(p.calls, [[true, 0.5]], "the edge keeps drawing through the fade-out")
	p.calls.clear()
	p.top_button.visible = false
	p._draw()
	assert_eq(p.calls.size(), 0, "once the chevron is hidden the edge is gone")

func test_attach_does_not_opt_in():
	var pane := Control.new()
	pane.size = Vector2(200, 100)
	add_child_autofree(pane)
	var hints := ScrollHints.attach(pane, pane)
	assert_false(hints.edge_shadow, "attach leaves the shadow off; the pane opts in")
