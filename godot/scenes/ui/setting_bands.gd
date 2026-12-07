class_name SettingBands
extends VBoxContainer
## A settings section's body: `setting_field` rows packed two per band, on one
## measured label column, with full-width blocks between them.
##
## Every `_add_*` builder used to append its own `HBox` label+control row, so
## the control's x differed per row and every field spent a whole line. The
## packer owns the row order instead: a field is measured (its label plus the
## control's natural width against half the content column) and either pairs
## with the next short field or takes the band alone. The label column is the
## widest label in the section, clamped 96-180 px, so every control starts at
## one x even when the labels differ.
##
## Sections that are one full-width block (the colour table, the reactive table,
## the command list, the shortcut cards, About) stay on a plain `VBoxContainer`;
## this class is only for System, Terminal, Appearance and Reasoning.
##
## The first layout is deferred: at construction the section may not have a
## width, and a rebuild inside a container's own sort would mutate the tree it
## is sorting. A resize or a compact-mode change schedules one idle pass.

## The horizontal gap between the two fields of a band. `_shape` subtracts it
## before halving the content width.
const BAND_GAP := UiTokens.SPACE_LG

## One entry per child, in order: `{kind: "field", row, control, wide}` or
## `{kind: "block", node}`. `wide` is the caller's declaration; the measured
## decision is recomputed per width and lives in `_shape_key`.
var _entries: Array[Dictionary] = []
## The live band rows, so a rebuild can detach their field rows before freeing.
## A band is an `HFlowContainer`: its minimum is its widest row, so a pair that
## no longer fits wraps the second row underneath instead of widening the
## section (the band's two-row cap still comes from `_shape`).
var _bands: Array[Container] = []
## Every field row in the section, including the dynamic Motion parameter rows
## a caller registers with `track()`; the column fit reads them all.
var _rows: Array[HBoxContainer] = []
## The band a following short field may still join; null after a wide field, a
## block, or a full two-field band.
var _open_band: Container = null
var _compact := false
## The width the section really has (the content host less the scroll margins),
## supplied by the panel. The container's own `size.x` can be inflated by a
## minimum-width band, so measuring against it would let a pair keep a width it
## cannot actually occupy.
var _available := 0.0
var _column := UiWidgets.LABEL_COLUMN
var _shape_key: Array = []
var _relayout_pending := false
var _rebuilding := false


func _init() -> void:
	add_theme_constant_override("separation", UiTokens.SPACE_MD)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	resized.connect(_queue_relayout)


## Add one setting field. A wide field owns its band; a short field joins the
## open band when there is room, otherwise it opens the next one. Returns the
## row `UiWidgets.setting_field` built.
func field(label: String, control: Control, wide := false, badge := "") -> HBoxContainer:
	var row := UiWidgets.setting_field(label, control, wide, badge)
	_entries.append({"kind": "field", "row": row, "control": control, "wide": wide})
	_rows.append(row)
	if wide:
		# A measured-wide field closes the preceding lone band; it never shares.
		_open_band = null
	if _open_band == null:
		_open_band = _new_band()
	_open_band.add_child(row)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if wide or _open_band.get_child_count() >= 2:
		_open_band = null
	_apply_column()
	return row


## Add a full-width block (a separator, a hint, a title, the colour table, the
## reactive host). A following field starts a new band. Every top-level child of
## a converted section goes through `field()` or `block()`, so a rebuild can
## restore the exact order.
func block(node: Control) -> Control:
	_open_band = null
	_entries.append({"kind": "block", "node": node})
	add_child(node)
	return node


## Register a field row that is rebuilt inside a block (the Motion parameter
## rows) for the shared label column. It is not repacked into a band.
func track(row: HBoxContainer) -> void:
	if row == null or not is_instance_valid(row):
		return
	_rows.append(row)
	_apply_column()


## The current shared label column, for a block that builds its own rows.
func column_width() -> float:
	return _column


## The section's field rows, for the geometry tests.
func rows() -> Array:
	return _rows.duplicate()


## The live bands, for the packer tests.
func bands() -> Array:
	return _bands.duplicate()


## Below the design card's compact threshold every field is wide. The panel sets
## this from `_card_target_width()` on open and on a resize.
func set_compact(compact: bool) -> void:
	if _compact == compact:
		return
	_compact = compact
	_queue_relayout()


## Re-measure after a caller filled a control or rebuilt a tracked row (the
## Motion pickers add their items after the section is built, so their minimum
## width grows without a resize event on this container).
func request_relayout() -> void:
	_queue_relayout()


## The area the section can occupy. A change reclassifies the bands at idle.
func set_available_width(width: float) -> void:
	if is_equal_approx(_available, width):
		return
	_available = width
	_queue_relayout()


func _queue_relayout() -> void:
	if _relayout_pending:
		return
	_relayout_pending = true
	_relayout.call_deferred()


func _relayout() -> void:
	_relayout_pending = false
	if _rebuilding or size.x <= 1.0:
		return
	_prune_rows()
	_apply_column()
	# Only the panel's real width classifies the bands; the container's own
	# size.x can be inflated by a minimum-width band, and `set_available_width`
	# re-queues this pass when the width arrives.
	if _available <= 1.0:
		return
	var shape := _shape(_available)
	if shape != _shape_key:
		_shape_key = shape
		_rebuild(shape)
		_apply_column()
	_apply_band_widths()


## Give every row the width the band would have handed it before the flow
## change: a pair splits the section, a lone row owns it. An `HFlowContainer`
## sizes children to their minimum (`EXPAND_FILL` does nothing), so the old
## stretch must be written as a width - and one second-control column across
## bands needs the pair to be exactly half each. The widths come from the
## panel-supplied `_available`, never the band's own size: a band inflated by
## an old written minimum would otherwise re-write it and ratchet the section
## open. A row whose own content is wider keeps it (the combined minimum
## floors the written width), and flow then wraps its partner underneath
## instead of widening the section.
func _apply_band_widths() -> void:
	if _available <= 1.0:
		return
	for band in _bands:
		if band == null or not is_instance_valid(band):
			continue
		var width := (_available - BAND_GAP) * 0.5 if band.get_child_count() == 2 else _available
		for row in band.get_children():
			(row as Control).custom_minimum_size.x = width


## Drop freed rows before measuring; `_rows` also holds rows from a Motion
## parameter host that was rebuilt since the last pass.
func _prune_rows() -> void:
	var kept: Array[HBoxContainer] = []
	for row in _rows:
		if row != null and is_instance_valid(row):
			kept.append(row)
	_rows = kept


## The measured wide decision per field, in `_entries` order. It mirrors
## `_rebuild`'s grouping (at most two fields per band, reset at a block) and
## measures the pair exactly: two rows share a band only when their measured
## widths plus the gap fit the available width - not half of it each, which
## let a wide row pair with anything under the same half.
func _shape(available: float) -> Array:
	var shape: Array = []
	var band_width := 0.0
	var band_count := 0
	for entry in _entries:
		if str(entry["kind"]) != "field":
			band_width = 0.0
			band_count = 0
			continue
		var control: Control = entry["control"]
		var row_width := _column + UiTokens.SPACE_MD + UiWidgets.natural_width(control)
		var wide := _compact or bool(entry["wide"]) or band_count >= 2
		if not wide and band_count == 1:
			wide = band_width + BAND_GAP + row_width > available
		shape.append(wide)
		if wide:
			band_width = 0.0
			band_count = 0
		else:
			band_width += (BAND_GAP if band_count == 1 else 0.0) + row_width
			band_count += 1
	return shape


## Rebuild the bands for a new shape, preserving the entry order. Field rows and
## block nodes are moved, never rebuilt, so a control keeps its state and focus.
func _rebuild(shape: Array) -> void:
	_rebuilding = true
	for band in _bands:
		if band == null or not is_instance_valid(band):
			continue
		for row in band.get_children():
			band.remove_child(row)
		if band.get_parent() == self:
			remove_child(band)
		band.free()
	_bands.clear()
	for entry in _entries:
		if str(entry["kind"]) != "block":
			continue
		var node: Control = entry["node"]
		if node != null and is_instance_valid(node) and node.get_parent() == self:
			remove_child(node)
	_open_band = null
	var field_index := 0
	for entry in _entries:
		if str(entry["kind"]) == "block":
			var node: Control = entry["node"]
			if node != null and is_instance_valid(node):
				# A block is a full-width boundary: a field before it never
				# pairs with a field after it, even in the rebuild path.
				_open_band = null
				add_child(node)
			continue
		var row: HBoxContainer = entry["row"]
		if row == null or not is_instance_valid(row):
			continue
		var wide: bool = shape[field_index] if field_index < shape.size() else true
		field_index += 1
		if wide:
			var band := _new_band()
			band.add_child(row)
			row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_open_band = null
		elif _open_band == null:
			_open_band = _new_band()
			_open_band.add_child(row)
			row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			if _open_band.get_child_count() >= 2:
				_open_band = null
		else:
			_open_band.add_child(row)
			row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			if _open_band.get_child_count() >= 2:
				_open_band = null
	_rebuilding = false


func _apply_column() -> void:
	# At compact widths the widest label's own column would leave too little
	# room for the controls, so the clamp floor is also the ceiling.
	var clamp_width := UiWidgets.LABEL_COLUMN if _compact else UiWidgets.LABEL_COLUMN_MAX
	_column = UiWidgets.fit_label_column(_rows, clamp_width)


func _new_band() -> Container:
	var band := HFlowContainer.new()
	band.name = "Band"
	band.add_theme_constant_override("h_separation", BAND_GAP)
	band.add_theme_constant_override("v_separation", UiTokens.SPACE_XS)
	band.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_child(band)
	_bands.append(band)
	return band
