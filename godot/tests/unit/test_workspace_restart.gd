extends GutTest
# The restart command builder (GUI-190): pure so every platform branch is
# pinned without spawning - the target choice (AppImage over the vanishing
# mount path, bundle over the loose binary), the delayed exec, the user-arg
# forwarding and the --gpty-restart marker are all data, not side effects.

const WorkspaceScript := preload("res://scenes/terminal/workspace.gd")

func _build(os_name: String, exe: String, appimage: String, user_args: Array) -> Array:
	return WorkspaceScript._restart_command_for(os_name, exe, appimage, user_args)

## `[program, args]` unwrapped with the size the test names - so an index can
## never read past the end of a shape the builder changed (test-guards rule).
func _split(cmd: Array, want_args: int) -> Dictionary:
	assert_eq(cmd.size(), 2, "the handoff is [program, args]")
	var args: Array = cmd[1]
	assert_eq(args.size(), want_args, "the arg shape is what this branch documents")
	return {"program": str(cmd[0]), "args": args}

func test_linux_plain_binary_relaunches_the_executable_delayed():
	var cmd := _build("Linux", "/opt/gpty/gpty", "", [])
	var parts := _split(cmd, 5)
	assert_eq(parts["program"], "/bin/sh")
	var args: Array = parts["args"]
	assert_eq(args[1], "sleep 1; exec \"$@\"",
		"the one-second delay belongs to the handoff")
	assert_eq(args[3], "/opt/gpty/gpty")
	assert_eq(args[4], "--gpty-restart",
		"the marker arms serve_retrying in the child")

func test_linux_appimage_relaunches_the_image_not_the_mount():
	var cmd := _build("Linux", "/tmp/.mount_gptyAb/gpty", "/home/u/gpty-0.8.9.AppImage", [])
	var parts := _split(cmd, 5)
	var args: Array = parts["args"]
	assert_eq(args[3], "/home/u/gpty-0.8.9.AppImage",
		"the mount path disappears when this process exits; APPIMAGE survives it")

func test_linux_forwards_user_args_and_only_user_args():
	var cmd := _build("Linux", "/opt/gpty/gpty", "", ["--profile", "demo"])
	var parts := _split(cmd, 7)
	var args: Array = parts["args"]
	assert_eq(args.slice(4), ["--profile", "demo", "--gpty-restart"],
		"only what came after `--` travels; a launch-time renderer flag cannot " +
		"ride along and undo the Settings choice the restart exists to apply")

func test_macos_bundle_relaunches_through_launch_services():
	var cmd := _build("macOS", "/Applications/gPTY.app/Contents/MacOS/gpty", "", ["--x"])
	var parts := _split(cmd, 6)
	assert_eq(parts["program"], "/usr/bin/open")
	var args: Array = parts["args"]
	assert_eq(args[2], "/Applications/gPTY.app",
		"the path through the first .app is the bundle")
	assert_eq(args[3], "--args")
	assert_eq(args[4], "--x")
	assert_eq(args[5], "--gpty-restart")

func test_macos_loose_binary_uses_the_unix_form():
	var cmd := _build("macOS", "/tmp/gpty/gpty", "", [])
	var parts := _split(cmd, 5)
	assert_eq(parts["program"], "/bin/sh")
	var args: Array = parts["args"]
	assert_eq(args[3], "/tmp/gpty/gpty")

func test_windows_start_line_delays_quotes_and_marks():
	var cmd := _build("Windows", "C:\\Apps\\gpty.exe", "",
		["--log-file", "C:\\tmp\\a b.log"])
	var parts := _split(cmd, 2)
	assert_eq(parts["program"], "cmd.exe")
	var args: Array = parts["args"]
	assert_eq(args[0], "/c")
	var line := str(args[1])
	assert_true(line.begins_with("timeout /t 1 /nobreak >nul & start \"\" \"C:\\Apps\\gpty.exe\""),
		line)
	assert_true(line.ends_with('"--log-file" "C:\\tmp\\a b.log" "--gpty-restart"'),
		line + " - every forwarded arg and the marker are individually quoted")
