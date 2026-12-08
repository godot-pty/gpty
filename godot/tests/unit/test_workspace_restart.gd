extends GutTest
# The restart command builder (GUI-190, shaped by GUI-231): pure so every
# platform branch is pinned without spawning - the target choice (AppImage
# over the vanishing mount path, bundle through LaunchServices), the
# predecessor-pid wait that keeps the child from booting over the live
# parent's stores, the user-arg forwarding and the --gpty-restart marker.

const WorkspaceScript := preload("res://scenes/terminal/workspace.gd")

## The exact preamble the builder emits on Unix/macOS; `workspace.gd`'s
## `_wait_preamble()` and `scripts/smoke_pane_api.py`'s handoff case name the
## same string - change one, these two refuse.
const WAIT := (
	"sleep 1; i=0; while kill -0 \"$1\" 2>/dev/null; do "
	+ "i=$((i+1)); if [ \"$i\" -gt 100 ]; then break; fi; sleep 0.1; done; "
	+ "shift; exec \"$@\""
)

func _build(os_name: String, exe: String, appimage: String, user_args: Array,
		pid := "4242") -> Array:
	return WorkspaceScript._restart_command_for(os_name, exe, appimage, user_args, pid)

func _split(cmd: Array, want_args: int) -> Dictionary:
	assert_eq(cmd.size(), 2, "the handoff is [program, args]")
	var args: Array = cmd[1]
	assert_eq(args.size(), want_args, "the arg shape is what this branch documents")
	return {"program": str(cmd[0]), "args": args}

func test_linux_plain_binary_waits_for_the_predecessor_then_execs():
	var cmd := _build("Linux", "/opt/gpty/gpty", "", [])
	var parts := _split(cmd, 6)
	assert_eq(parts["program"], "/bin/sh")
	var args: Array = parts["args"]
	assert_eq(str(args[0]), "-c")
	assert_eq(str(args[1]), WAIT,
		"the pid wait is the shipped preamble, not an ad-hoc delay")
	assert_eq(str(args[2]), "sh")
	assert_eq(str(args[3]), "4242", "the wait tests this very pid")
	assert_eq(str(args[4]), "/opt/gpty/gpty")
	assert_eq(str(args[5]), "--gpty-restart",
		"the marker arms serve_retrying in the child")

func test_linux_appimage_relaunches_the_image_not_the_mount():
	var cmd := _build("Linux", "/tmp/.mount_gptyAb/gpty", "/home/u/gpty-0.8.9.AppImage", [])
	var parts := _split(cmd, 6)
	var args: Array = parts["args"]
	assert_eq(str(args[4]), "/home/u/gpty-0.8.9.AppImage",
		"the mount path disappears when this process exits; APPIMAGE survives it")

func test_linux_forwards_user_args_and_only_user_args():
	var cmd := _build("Linux", "/opt/gpty/gpty", "", ["--profile", "demo"])
	var parts := _split(cmd, 8)
	var args: Array = parts["args"]
	assert_eq(args.slice(4), ["/opt/gpty/gpty", "--profile", "demo", "--gpty-restart"],
		"only what came after `--` travels; a launch-time renderer flag cannot " +
		"ride along and undo the Settings choice the restart exists to apply")

func test_macos_bundle_launches_open_behind_the_same_wait():
	var cmd := _build("macOS", "/Applications/gPTY.app/Contents/MacOS/gpty", "", ["--x"])
	var parts := _split(cmd, 11)
	assert_eq(parts["program"], "/bin/sh")
	var args: Array = parts["args"]
	assert_eq(str(args[1]), WAIT)
	assert_eq(str(args[3]), "4242")
	assert_eq(str(args[4]), "/usr/bin/open")
	assert_eq(str(args[7]), "/Applications/gPTY.app",
		"the path through the first .app is the bundle")
	assert_eq(str(args[8]), "--args")
	assert_eq(str(args[9]), "--x")
	assert_eq(str(args[10]), "--gpty-restart")

func test_macos_loose_binary_uses_the_unix_form():
	var cmd := _build("macOS", "/tmp/gpty/gpty", "", [])
	var parts := _split(cmd, 6)
	assert_eq(parts["program"], "/bin/sh")
	var args: Array = parts["args"]
	assert_eq(str(args[4]), "/tmp/gpty/gpty")

func test_windows_powershell_waits_on_the_pid_then_starts_detached():
	var cmd := _build("Windows", "C:\\Apps\\gpty.exe", "",
		["--log-file", "C:\\tmp\\a b.log"], "9")
	var parts := _split(cmd, 5)
	assert_eq(parts["program"], "powershell.exe")
	var args: Array = parts["args"]
	assert_eq(str(args[0]), "-NoProfile")
	assert_eq(str(args[1]), "-ExecutionPolicy")
	assert_eq(str(args[2]), "Bypass")
	assert_eq(str(args[3]), "-Command")
	var line := str(args[4])
	assert_true(line.contains("Get-Process -Id 9 -ErrorAction SilentlyContinue"),
		"cmd cannot poll a live pid without spawning a poller: %s" % line)
	assert_true(line.contains("-and ($n -lt 100)"),
		"the pid wait is bounded like serve_retrying's window: %s" % line)
	assert_true(line.contains("Start-Process -FilePath 'C:\\Apps\\gpty.exe'"), line)
	assert_true(line.ends_with("-ArgumentList '--log-file','C:\\tmp\\a b.log','--gpty-restart'"),
		line + " - every forwarded arg and the marker are individually quoted")

func test_windows_quotes_apostrophes_the_powershell_way():
	var cmd := _build("Windows", "C:\\g.exe", "", ["it's"], "7")
	var parts := _split(cmd, 5)
	var args: Array = parts["args"]
	var line := str(args[4])
	assert_true(line.contains("'it''s'"), line)
