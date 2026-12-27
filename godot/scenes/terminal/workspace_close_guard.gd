class_name WorkspaceCloseGuard
extends RefCounted
# Close authority for GUI-157: running/unsaved close walks, quit/restart flows,
# restart-command pure helpers, the quit-asking guard, and the quit/spawn seams.
# Created by `Workspace` before `_ready()` with the live Session, a weak host,
# and the root's save/quit callbacks; no autoload or tree work in the
# constructor and no reach-through to `Workspace` internals.

## Panes named in the running-work confirmation before the rest are counted;
## a bulk close of sixteen panes must still be readable in one dialog.
const RUNNING_ASK_MAX_NAMES := 8

## Live canonical workspace state; re-bound when `Workspace._session` is
## replaced (a test fixture can inject a Session subclass).
var session: WorkspaceSession
var _host_ref: WeakRef
## Persist the workspace store before a restart hands off to the new process.
var _save: Callable
## The quit itself, behind a seam: tests replace it to observe a close request
## without ending the run. Injected from the root so this RefCounted never
## reaches for the scene tree.
var quit_action: Callable = Callable()
## The restart's spawn behind a seam (GUI-190): tests replace it to watch the
## handoff without launching a second window. `OS.create_process` answers the
## child's PID, or -1 when it could not start.
var spawn_process: Callable = func(exe: String, args: Array) -> int:
	return OS.create_process(exe, args)
## A pane-ask walk for quitting/restarting is in flight.
var quit_asking: bool = false

func _init(
	session_ref: WorkspaceSession,
	host: Node,
	save: Callable = Callable(),
	quit: Callable = Callable(),
) -> void:
	session = session_ref
	_host_ref = weakref(host) if host != null else null
	_save = save
	quit_action = quit

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node else null

## The running-work confirmation's first line: the caller's action phrase, then
## how much of the set it would stop. Both counts are panes, not processes: a
## pane's foreground job can be a whole process group.
static func running_ask_intro(action: String, busy: int, total: int) -> String:
	if total <= 1:
		return "%s will stop a running process:" % action
	if busy == total:
		return "%s will stop running processes in all %d panes:" % [action, total]
	if busy == 1:
		return "%s will stop a running process in 1 of %d panes:" % [action, total]
	return "%s will stop running processes in %d of %d panes:" % [action, busy, total]

## One pane line of that dialog: its label, the name a user reads for it, and
## its workspace unless the intro already named the workspace.
static func running_ask_entry(
		label: String, display: String, workspace_name: String, qualify: bool) -> String:
	var entry := A11y.one_line(label)
	var shown := A11y.one_line(display)
	if shown != "":
		entry += " (%s)" % shown
	if qualify:
		var ws_shown := A11y.one_line(workspace_name)
		if ws_shown != "":
			entry = "'%s': %s" % [ws_shown, entry]
	return entry

## Ask `bodies` in order whether they may be destroyed, then run `next`. A
## pane that answers no stops the walk: `declined` runs (when given) and
## `next` never does, so the action behind the walk is cancelled as a whole.
##
## Two questions, in a deliberate order. Stopping processes still running in
## the panes is the *action's* hazard, so it is asked once for the whole set
## (`ask_running_then`) — a workspace close must not raise one dialog per
## terminal. What a pane must ask about itself (the wiki's Save/Discard) goes
## through the per-pane contract. `ask_running` is false only for an IPC
## action, whose caller cannot answer a dialog and has already been refused
## for unsaved work: naming the action is its consent to stop processes.
func ask_close_then(
		bodies: Array, next: Callable, declined := Callable(),
		ask_running := true, action := "Closing", qualify_entries := true) -> void:
	if ask_running:
		ask_running_then(
			bodies, func(): _ask_close_step(bodies, 0, next, declined), declined,
			action, qualify_entries)
	else:
		_ask_close_step(bodies, 0, next, declined)

## One consent for the processes a whole action would stop.
##
## `has_running_work` is exact where the platform can tell (Unix foreground
## process group) and conservative where it cannot (Windows: a live shell).
## A clean action calls `next` synchronously, so nothing is shown for a close
## that loses nothing.
##
## `action` is the caller's phrase for what is about to happen ("Closing the
## 'git' workspace", "Quitting"); `qualify_entries` is false when that phrase
## already names the workspace, so the pane lines do not repeat it. `ok_text`
## is the consent's verb (GUI-190): a restart asks the same question and
## answers it with "Restart anyway", never the close's "Close anyway".
func ask_running_then(
		bodies: Array, next: Callable, declined := Callable(),
		action := "Closing", qualify_entries := true,
		ok_text := "Close anyway") -> void:
	var busy: Array = []
	var total := 0
	for body in bodies:
		if not is_instance_valid(body):
			continue
		total += 1
		if body.has_running_work():
			busy.append(body)
	if busy.is_empty():
		next.call()
		return
	var names := PackedStringArray()
	var shown := mini(busy.size(), RUNNING_ASK_MAX_NAMES)
	for i in shown:
		var body = busy[i]
		var display := str(body.call("display_name")) if body.has_method("display_name") else ""
		var ws_name := ""
		if body is Control:
			ws_name = str(session.workspace_for_body(body).get("name", ""))
		names.append(running_ask_entry(
			str(body.get("pane_label")), display, ws_name, qualify_entries))
	if busy.size() > shown:
		names.append("…and %d more" % (busy.size() - shown))
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var dialog := AppDialog.confirm(host, "Stop running processes?")
	dialog.name = "RunningWorkConfirm"
	AppDialog.set_text(dialog, (
		"%s\n\n%s\n\n%s?"
		% [running_ask_intro(action, busy.size(), total), "\n".join(names), ok_text]))
	dialog.ok_button_text = ok_text
	dialog.cancel_button_text = "Cancel"
	dialog.confirmed.connect(func():
		dialog.hide()
		dialog.queue_free()
		next.call()
	)
	dialog.canceled.connect(func():
		dialog.hide()
		dialog.queue_free()
		if declined.is_valid():
			declined.call()
	)
	AppDialog.popup(dialog)

func _ask_close_step(bodies: Array, index: int, next: Callable, declined: Callable) -> void:
	while index < bodies.size() and not is_instance_valid(bodies[index]):
		index += 1  # freed while an earlier pane was asking
	if index >= bodies.size():
		next.call()
		return
	var body = bodies[index]
	body.request_close(func(proceed: bool):
		if not proceed:
			if declined.is_valid():
				declined.call()
			return
		_ask_close_step(bodies, index + 1, next, declined)
	)

## Quit the app — the one quit path, reached by the window manager's close
## request, the titlebar's close button and the shutdown flag. Panes holding
## unsaved work are asked first, and a Cancel cancels the quit. A second
## request during the walk is ignored rather than stacking dialogs; the flag
## clears when the walk ends, so a request after a cancelled one still works.
## `ask_running` is false only for the shutdown flag: the IPC caller cannot
## answer the running-work dialog and naming `daemon stop` is its consent to
## stop processes (the grammar of the `ask_close_then` comment). The per-pane
## unsaved-work walk runs either way.
func request_quit(ask_running := true) -> void:
	if quit_asking:
		return
	quit_asking = true
	ask_close_then(
		session.all_pane_bodies(),
		func():
			quit_asking = false
			quit_action.call(),
		func(): quit_asking = false,
		ask_running, "Quitting",
	)

## Restart gPTY in place to apply pending startup settings (GUI-190). The
## same consent as a quit - every pane's shell is named and stopped - under
## the restart's grammar: the layout restores, the processes do not, so
## "Restart now" is never the silent default. A clean workspace skips the
## dialog exactly as a close does. The `quit_asking` guard makes a second
## request during the walk a no-op rather than a second dialog; Cancel
## clears it so a later request still works.
func request_restart() -> void:
	if quit_asking:
		return
	quit_asking = true
	ask_running_then(
		session.all_pane_bodies(),
		func():
			quit_asking = false
			_restart_now(),
		func(): quit_asking = false,
		"Restarting", true, "Restart anyway",
	)

## Save first, then hand off: `save_settings` writes the pending renderer's
## `user://override.cfg`, the injected save writes the workspace the new window
## restores. A failed spawn leaves this window up - the user closes it by
## hand rather than losing the GUI to a race. `_exit_tree`'s duplicate save
## after a successful one is harmless.
func _restart_now() -> void:
	SettingsManager.save_settings()
	if _save.is_valid():
		_save.call()
	var cmd := restart_command()
	var pid: int = spawn_process.call(cmd[0], cmd[1])
	if pid <= 0:
		ToastManager.error(
			"gPTY could not start a new process. Close this window and launch gPTY again.")
		return
	quit_action.call()

## The restart's wait preamble (GUI-231): the child must not boot while the
## predecessor is alive - an early boot restores (and quarantines) stores the
## running parent still owns, which CI caught on Windows. The one-second
## floor stays for the store-write path; the pid poll ends the overlap
## itself, bounded at ~10 s so a wedged predecessor cannot strand the restart
## forever - past the cap the child boots anyway and `serve_retrying`'s own
## window turns the still-live refusal into today's clean exit. The test
## matrix and the smoke case's mirror pin this exact string.
static func wait_preamble() -> String:
	return ("sleep 1; i=0; while kill -0 \"$1\" 2>/dev/null; do "
		+ "i=$((i+1)); if [ \"$i\" -gt 100 ]; then break; fi; sleep 0.1; done; "
		+ "shift; exec \"$@\"")

## The relaunch command for this platform: `[program, args]`. Only what came
## after `--` is forwarded (never `OS.get_cmdline_args()`), so a launch-time
## `--rendering-method` or `--rendering-driver` cannot silently undo the
## Settings choice the restart exists to apply. The wrapper waits for `pid`
## (this process) to disappear - bounded, see `wait_preamble()` - then execs
## the app; `serve_retrying` remains the belt-and-braces window for a crash
## that left a stale socket. Pure so the unit matrix needs no OS.
static func restart_command_for(os_name: String, exe: String, appimage: String,
		user_args: Array, pid: String) -> Array:
	if os_name == "Windows":
		# PowerShell owns the pid wait: cmd cannot test a live process without
		# spawning a poller per tick, and `start` detaches the child anyway.
		var arg_list := ""
		for arg in user_args:
			arg_list = "%s'%s'," % [arg_list, str(arg).replace("'", "''")]
		arg_list += "'--gpty-restart'"
		var line := (
			"Start-Sleep -Milliseconds 1000; "
			+ "$n = 0; while ((Get-Process -Id %s -ErrorAction SilentlyContinue) "
			+ "-and ($n -lt 100)) { Start-Sleep -Milliseconds 100; $n++ }; "
			+ "Start-Process -FilePath '%s' -ArgumentList %s"
		) % [pid, exe.replace("'", "''"), arg_list]
		return ["powershell.exe",
			["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", line]]
	var program_args: Array
	if os_name == "macOS" and exe.contains(".app/Contents/MacOS/"):
		# A bundled app is asked through LaunchServices, the path through the
		# first `.app`; the wait preamble wraps `open` like any target.
		var bundle := exe.substr(0, exe.find(".app") + 4)
		program_args = ["/usr/bin/open", "-n", "-a", bundle, "--args"]
	else:
		var target := exe
		if os_name == "Linux" and appimage != "":
			# An AppImage's own executable path points inside the temporary
			# /tmp/.mount_* directory that disappears when it exits.
			target = appimage
		program_args = [target]
	program_args.append_array(user_args)
	program_args.append("--gpty-restart")
	var sh_args: Array = ["-c", wait_preamble(), "sh", pid]
	sh_args.append_array(program_args)
	return ["/bin/sh", sh_args]

func restart_command() -> Array:
	return restart_command_for(OS.get_name(), OS.get_executable_path(),
		OS.get_environment("APPIMAGE"), OS.get_cmdline_user_args(),
		str(OS.get_process_id()))

## Capture-only seam (GUI-199): stage the real restart consent card without
## `request_restart`'s spawn-and-quit behind it. The walk's next and declined
## are empty callables, so nothing launches even if the capture clicked OK.
func stage_restart_dialog() -> void:
	ask_running_then(session.all_pane_bodies(), Callable(), Callable(),
		"Restarting", true, "Restart anyway")
