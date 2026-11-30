---
name: gpty-localization
description: "Prepare or implement i18n/l10n and RTL support in gPTY: TranslationServer, semantic keys, CSV ?context/?plural, Godot 4.7 POT accessibility extraction, auto_translate_mode exclusions for terminal/file text, and RTL structured_text_type. Use when adding translations or auditing localization readiness for v1.0."
---

# Localization & RTL in gPTY (Godot 4.7+)

> **When NOT to load:** Normal English chrome edits without i18n wiring, or terminal Unicode/CJK glyph rendering (`docs/content/docs/agents/pitfalls-terminal.md`).

## 1. Critical gPTY Exclusion Rule (`auto_translate_mode`)

Godot `Control` nodes automatically run `tr()` on `text`, `tooltip_text`, and `placeholder_text` when `auto_translate_mode` is inherited. **Always set:**
```gdscript
control.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
```
on any control displaying **user-authored or program output**: terminal titles from OSC, file/directory paths (`FileTreePane`), code viewer buffers, note bodies/titles (`WikiPane`), CLI stdout (`CliViewPane`), IPC error payloads, or saved command snippets. Otherwise user text colliding with a translation key is silently rewritten.

## 2. Translation Keys, Formatting & CSV Plurals

- **Semantic keys:** `MENU_FILE_OPEN`, `SETTINGS_TAB_APPEARANCE`, `PANE_CLOSE_CONFIRM` (never English-as-key for production UI, which breaks on copy tweaks).
- **Format *after* `tr()`:**
  ```gdscript
  var msg: String = tr("PANE_RESTORED_COUNT") % [restored, total] # RIGHT
  # tr("PANE_RESTORED_COUNT" % ...)                              # WRONG
  ```
- **CSV `?context` and `?plural` (Godot 4.6+):** Use `?context` when one key has distinct UI meanings (`"Open"` verb vs state) and continuation rows (empty first column) under `?plural` for 3+-form languages. Note auto-translation skips `?context`/`?plural` rows — call `tr()` / `tr_n()` explicitly (`OptimizedTranslation` compression is skipped on CSVs using them).

## 3. Godot 4.7 & 4.8 Localization Features

- **Godot 4.7+ POT accessibility extraction:** Godot's POT generator automatically extracts `Control.accessibility_name` and `accessibility_description`, making gPTY's `A11y` labels translatable without duplicate key lists.
- **Godot 4.7+ `Control.translation_context`:** Sets per-control disambiguation context (`StringName`) used for both live translation and POT generation.
- **Godot 4.7+ `EditorTranslationParserPlugin._customize_strings()`:** Hook to inject or filter internal marker strings (`$...`) during POT generation.
- ⚠️ **Changed in Godot 4.7:** `OptimizedTranslation.generate()` now returns `bool` instead of `void`.
- **Godot 4.5+ Editor preview:** Use **View → Preview Translation** in the 2D editor to catch clipping on longer German/Japanese labels without launching Play mode.
- **Godot 4.8+ forward watch:** `OS.get_preferred_locales()` + `TranslationServer.compare_locales()` picks the best shipped locale on first run rather than trusting `OS.get_locale()` alone.

## 4. RTL & Technical Strings (`structured_text_type`)

- `TranslationServer` has **no signals** — react to runtime locale switches via `_notification(what)`:
  ```gdscript
  func _notification(what: int) -> void:
  	if what == NOTIFICATION_TRANSLATION_CHANGED:
  		_refresh_rtl_and_labels()
  ```
- Use `Control.LAYOUT_DIRECTION_APPLICATION_LOCALE` (4.4+; `LAYOUT_DIRECTION_LOCALE` is a deprecated alias) on chrome containers.
- Set `structured_text_type` (`TextServer.STRUCTURED_TEXT_FILE`, `STRUCTURED_TEXT_URI`) on path/URL labels so `/usr/local/bin` or `https://...` never reverses in RTL locales; in `RichTextLabel` BBCode, isolate LTR spans with `[lri]...[pdi]`.
- Ensure bundled fonts cover target scripts (Dejavu/Noto/CJK/Arabic) and never hardcode fixed label widths on translated buttons/tabs.
