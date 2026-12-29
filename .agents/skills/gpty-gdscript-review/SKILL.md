---
name: gpty-gdscript-review
description: "Review GDScript changes in gPTY against Godot 4.7+ language traps, async/lambda lifecycle bugs, signal/node hygiene, and gPTY's enforced UI/FFI/persistence invariants. Use when reviewing GDScript PRs, auditing pane/UI scripts, diagnosing subtle GDScript bugs, or writing/changing GDScript under godot/."
---

# GDScript Code Review in gPTY (Godot 4.7+)

> **When NOT to load:** Pure Rust crate changes (`docs/content/docs/agents/rust.md`), UI pixel/contrast/focus-audit captures (`gpty-ui-review`), or multi-pass local-model sweeps (`local-model-code-review`).

## 1. gPTY Automated Gate & House Invariants (Check First)

1. **Controls (`scripts/check-ui-widgets`):** Interactive controls under `godot/scenes/` must be built via `UiWidgets` (no raw `Button.new()`, `OptionButton.new()`, `CheckBox.new()`, `CheckButton.new()`, `LineEdit.new()`, `SpinBox.new()`, `TextEdit.new()`, `ScrollContainer.new()`, `ColorPickerButton.new()`, unless marked `# widgets-ok: <why>`). Use `UiWidgets.radio_group` (2–4 options) and `toggle` (`CheckButton`), not `CheckBox`.
2. **Colors & Themes (`scripts/check-theme-tokens`):** No `add_theme_color_override()` and no `UiPalette.active()` at class-body/initializer level (`# theme-ok: <why>`). Read palette colors at draw time or use `UiTheme` type variations (`MUTED_LABEL`, `DANGER_LABEL`, `WARNING_LABEL`, `ACCENT_BUTTON`, `SELECTED_ROW`).
3. **Modals & Links:** Dialogs go through `AppDialog` (`popup()`, never `popup_centered()` or raw `ConfirmationDialog.new()`). Outbound URLs go through `ExternalLink.open()`, never `OS.shell_open()`.
4. **Persistence & Paths:** Managers extend `BasePersistenceManager` (`_read_file`/`_write_file`, typed `_as_*` loaders, 0600 atomic writes — never inline `FileAccess.open()` or `.tres`/`.res` on user paths). Real filesystem checks use `BasePersistenceManager.is_real_absolute_path()`, not `String.is_absolute_path()` (which is true for `res://`/`user://`).
5. **FFI & Logging:** Pass untyped `Array` across `gdext`, never `Array[Dictionary]`; serialize complex `#[func]` inputs as JSON `GString`. Never log terminal/pane content above `debug`.
6. **Scrollbars & Focus:** Scrollable panes attach `ScrollHints`; disabled toolbar buttons set `focus_mode = FOCUS_NONE`; mouse-only `FOCUS_NONE` buttons declare `KeyboardFocus.declare_mouse_only(...)`.
7. **Workspace decomposition (`scripts/check-workspace-extraction`):** `workspace.gd` is the composition root plus gated/production facade; new workspace behaviour belongs in the owning `workspace_*` coordinator. The gate holds the 13 coordinator line/function ceilings, a 1,247-line `workspace.gd` cap and its exact 99-function allowlist; changing an allowlisted function or a budget is a deliberate ratchet update, never silent growth.

## 2. Godot 4.7+ Language & Typing Traps

- ⚠️ **Override return-type inheritance (4.7+):** Overriding a method whose base signature declares `-> Type` inherits that return type — omitting an explicit `return` is a parse error in 4.7.
- ⚠️ **`ClassDB.class_exists()` (4.7+):** Replaces deprecated `type_exists()`.
- ⚠️ **Packed-array property setters (4.7+):** Element writes like `obj.packed_prop[i] = x` no longer invoke the property setter (`CONFUSABLE_TEMPORARY_MODIFICATION`). Copy to a local, mutate, and reassign the whole array.
- **Typed `Array` rules:** `Array[Subclass]` is not assignable to `Array[Base]` directly (`typed.assign(other)`), and `JSON.parse()` returns untyped `Array` (iterate and append element-by-element).
- **`:=` on `Variant`:** Reading a property off an untyped `Variant` base (`ws._palette._field`) fails `:=` inference — annotate the type explicitly.
- **Default parameters evaluate at load time:** `func f(x := some_var)` captures `some_var` once at script load; use sentinel defaults (`-1`) instead.
- **Check `is` before `as`:** `as` returns `null` silently on type mismatch; pair with `is` when the type is not guaranteed.
- **4.8+ warning watch:** `ONREADY_WITH_CAST` flags `@onready var x := $Foo as Foo`.

## 3. Async (`await`), Lambda & Signal Lifecycle Traps

- **`await` in `_ready()`:** The first `await` returns control to the parent, so parent `_ready()` sees an uninitialized child. Finish synchronous state before `await`, or expose `is_initialized` + an `initialized` signal.
- **Unbounded `await`:** Never `await` a signal that may never fire without pre-checking the condition or racing against a `SceneTreeTimer` (disconnect both signals on completion).
- **Freed objects across `await`:** Re-check external nodes with `is_instance_valid(target)` after every `await` (if `self` is freed, the coroutine stops silently — `is_instance_valid(self)` after `await` is dead code).
- **Lambda traps:**
  - Primitives are captured **by value** (`CONFUSABLE_CAPTURE_REASSIGNMENT`) — mutate a member var, `Dictionary`, or `Array` instead.
  - A lambda that does not reference `self` belongs to the `GDScript` resource, not the `Node`, so freeing the node does **not** disconnect it — disconnect in `_exit_tree()` or use a bound method.
  - Inline closures stored on autoloads (`ShortcutManager.* = func(): ...`) capture the enclosing node and dangle after `_exit_tree()` — reset callbacks in `_exit_tree()`.
- **RefCounted cycles:** Parent↔child `RefCounted` back-pointers leak (`WeakRef` breaks the cycle).
- **Signal hygiene:** Past-tense signal names (`health_changed`, not `update_health`); never call `free()` or rebuild a container's own row synchronously inside its own `item_selected`/signal callback (`call_deferred` or `queue_free()`); use `set_deferred()` for physics state mutations inside callbacks.
- **Metaprogramming security:** Never call `obj.call(untrusted_str)` without matching against an explicit `PackedStringArray` allowlist (`call("free")` deletes the object).

## 4. Review Output Format

Report findings under **Critical** (crashes, leaks, security/gate failures), **Improvements** (maintainability, typing, edge cases), and **Positive** (verified good patterns), citing exact `file:line` and concrete fixes.
