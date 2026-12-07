class_name MockAutoloads
# Test helper: overrides autoload singletons to use in-memory storage.
# Call setup() before each test, teardown() after each test.
#
# Uses set_script() to replace the script on existing autoload nodes.
# This preserves the global name bindings (SettingsManager, etc.) while
# redirecting _read_file/_write_file to an in-memory Dictionary.
#
# File I/O never touches disk — all reads/writes go to the shared _store.

# ── In-memory storage ──────────────────────────────────────────────────

static var _store: Dictionary = {}
static var _original_scripts: Dictionary = {}

static func set_store(key: String, value):
	_store[key] = value

static func get_store(key: String):
	return _store.get(key, {})

## Drop a key so a test can model a store file that has never been written.
static func remove_store(key: String):
	_store.erase(key)

static func has_store(key: String) -> bool:
	return _store.has(key)

# ── Write counting ─────────────────────────────────────────────────────
#
# A mocked manager's `_write_file` is a write, so a test can assert that a
# store is *not* rewritten when the value did not change — the file's bytes
# are identical either way, so content alone cannot prove it.

static var _writes: Dictionary = {}

static func note_write(key: String):
	_writes[key] = int(_writes.get(key, 0)) + 1

## How many `_write_file` calls landed on `key` since `setup()`.
static func write_count(key: String) -> int:
	return int(_writes.get(key, 0))

# ── Setup / teardown ───────────────────────────────────────────────────

static func setup():
	_store.clear()
	_writes.clear()
	_original_scripts.clear()

	_override_script("SettingsManager", _MockSettingsManager)
	_override_script("ProfileManager", _MockProfileManager)
	_override_script("WorkspaceStore", _MockWorkspaceStore)
	_override_script("ConceptManager", _MockConceptManager)
	_override_script("PaneEnvStore", _MockPaneEnvStore)
	_override_script("PaneCwdStore", _MockPaneCwdStore)
	_override_script("PaneSchemeStore", _MockPaneSchemeStore)
	_override_script("PaneInspectorStore", _MockPaneInspectorStore)
	_override_script("TrustedStore", _MockTrustedStore)
	_override_script("LinkWeightsStore", _MockLinkWeightsStore)
	_override_script("SavedCommandStore", _MockSavedCommandStore)
	_override_script("VaultRegistry", _MockVaultRegistry)

	# Integration fixtures start from the pre-change shape: one workspace
	# with one terminal. A test of the zero-workspace state replaces this with
	# `set_store(WorkspaceStore.FILE, {"active": 0, "workspaces": []})`; a test
	# of a true first run removes the key with `remove_store(WorkspaceStore.FILE)`
	# so the legacy-layout migration is eligible. The store's own unit tests
	# clear it to test a missing file.
	_store[WorkspaceStore.FILE] = {
		"active": 0,
		"workspaces": [{
			"name": "Workspace 1",
			"layout": [{
				"col": 0, "row": 0,
				"cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
				"settings": {"type": "terminal"},
			}],
		}],
	}

	# For node-only autoloads, just ensure they're valid nodes
	# (they exist from project.godot autoload registration)

static func teardown():
	_restore_script("ConceptManager")
	_restore_script("SettingsManager")
	_restore_script("ProfileManager")
	_restore_script("WorkspaceStore")
	_restore_script("PaneEnvStore")
	_restore_script("PaneCwdStore")
	_restore_script("PaneSchemeStore")
	_restore_script("PaneInspectorStore")
	_restore_script("TrustedStore")
	_restore_script("LinkWeightsStore")
	_restore_script("SavedCommandStore")
	_restore_script("VaultRegistry")
	_store.clear()
	_writes.clear()
	_original_scripts.clear()

static func _override_script(name: String, mock_class):
	var root = Engine.get_main_loop().root
	var node = root.get_node(name)
	_original_scripts[name] = node.get_script()
	node.set_script(mock_class)

static func _restore_script(name: String):
	var root = Engine.get_main_loop().root
	var node = root.get_node_or_null(name)
	if node and _original_scripts.has(name):
		node.set_script(_original_scripts[name])

# ── Mock subclasses ────────────────────────────────────────────────────

class _MockSettingsManager extends "res://scenes/autoloads/settings_manager.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _write_text(path: String, text: String) -> bool:
		MockAutoloads.set_store("text:" + path, text)
		return true
	func _read_text(path: String) -> String:
		var v = MockAutoloads.get_store("text:" + path)
		return v if v is String else ""
	func _remove_text(path: String) -> void:
		MockAutoloads.remove_store("text:" + path)
	func _on_init():
		# Skip loading from disk during _ready
		pass

class _MockProfileManager extends "res://scenes/autoloads/profile_manager.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		pass

class _MockWorkspaceStore extends "res://scenes/autoloads/workspace_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func has_store() -> bool:
		return MockAutoloads.has_store(FILE)
	func _on_init():
		pass


class _MockConceptManager extends "res://scenes/autoloads/concept_manager.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		pass


## The env store loads through the mocked backend, so a test can seed
## `MockAutoloads.set_store(PaneEnvStore.ENV_FILE, ...)` and then call
## `PaneEnvStore.reload()` to see the seeded file.
class _MockPaneSchemeStore extends "res://scenes/autoloads/pane_scheme_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()

class _MockPaneEnvStore extends "res://scenes/autoloads/pane_env_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()


## The inspector store loads through the mocked backend, so a test can seed
## `MockAutoloads.set_store(PaneInspectorStore.STATE_FILE, ...)` and then call
## `PaneInspectorStore.reload()` to see the seeded file.
class _MockPaneInspectorStore extends "res://scenes/autoloads/pane_inspector_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()


## The per-pane directory store loads through the mocked backend, so a test can
## seed `MockAutoloads.set_store(PaneCwdStore.DIR_FILE, ...)` and then call
## `PaneCwdStore.reload()` to see the seeded file.
class _MockPaneCwdStore extends "res://scenes/autoloads/pane_cwd_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()


## The consent store loads through the mocked backend, so a test can seed
## `MockAutoloads.set_store(TrustedStore.TRUSTED_FILE, ...)` and then call
## `TrustedStore.reload()` to see the seeded file.
class _MockTrustedStore extends "res://scenes/autoloads/trusted_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()


## The declared-weight store loads through the mocked backend, so a test can
## seed `MockAutoloads.set_store(LinkWeightsStore.WEIGHTS_FILE, ...)` and then
## call `LinkWeightsStore.reload()` to see the seeded file.
class _MockLinkWeightsStore extends "res://scenes/autoloads/link_weights_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()
## The saved-command store loads through the mocked backend, so a test can
## seed `MockAutoloads.set_store(SavedCommandStore.COMMANDS_FILE, ...)` and then
## call `SavedCommandStore.reload()` to see the seeded file.
class _MockSavedCommandStore extends "res://scenes/autoloads/saved_command_store.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
	func _on_init():
		reload()


class _MockVaultRegistry extends "res://scenes/autoloads/vault_registry.gd":
	func _read_file(path: String) -> Dictionary:
		return MockAutoloads.get_store(path)
	func _write_file(path: String, data: Dictionary):
		MockAutoloads.note_write(path)
		MockAutoloads.set_store(path, data)
