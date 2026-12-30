#!/usr/bin/env python3
"""Live pane-API smoke: boots the GUI headless and drives the JSON-RPC CLI
end-to-end (new-pane -> status (one pane, then every pane) -> inject ->
wait -> read -> scrollback -> broadcast -> pane-run exit code -> concept
from output -> cli_view stdout -> wiki pane -> pane-view -> media pane -> vault search/read/weight ->
plugin-provided profile -> kill), plus a Linux-only process-hardening check
(a pane must not read the GUI's or a CLI client's environment) and
subscribe/eventsPoll on the event listener.

One harness for every platform: the transport is the only difference between
Unix and Windows (named pipe vs Unix socket), so the flow is written once and
runs on both — `python3 scripts/smoke_pane_api.py` on Unix,
`python scripts/smoke_pane_api.py` on Windows (whose Godot binary is an .exe
and whose interpreter is `python`). The pane commands it injects are the only
branch that has to know the shell family: the Windows default shell is
`cmd.exe`, which has no `seq`.

Usage:
  python3 scripts/smoke_pane_api.py
  python3 scripts/smoke_pane_api.py --renderer-smoke [driver ...]

`--renderer-smoke` runs the real-display renderer launches instead of the pane
API flow: one default launch, then one per named driver (none unless given),
the Settings `override.cfg` launch, and the restart-wrapper boot leg. A named
driver must be one of: vulkan, d3d12, opengl3, opengl3_angle, opengl3_es.

The event listener has no auth and is read-only, so the client here is a plain
line-delimited JSON-RPC call over the platform transport.

Requires: the pinned Godot resolved by scripts/godot-select (`GODOT=<path>`
overrides but must match scripts/godot-version.json), cargo, and the CLI built
from this tree. Every per-user directory is sandboxed in `self.tmp`: on Unix the XDG
data/state roots, and on every platform `GPTY_TEST_USER_DIR` — the seam
`BasePersistenceManager` and the gdext history database honor — because Godot
resolves `user://` through the Known Folder API on Windows, which no
environment variable redirects. Windows also gets `LOCALAPPDATA`/`APPDATA`
for gpty's Rust state and data directories, and Godot's own engine log is
moved with `--log-file`. Nothing is backed up or restored, because nothing
outside the sandbox is written: the concept seed, the plugin record and the
vault index live in the run's own directories and vanish with them.

Exit 0 and "PASS" on success; non-zero with "FAIL [step]: ..." and the tail of
the Godot log otherwise. Reads and writes only inside the repo (plus the
sandbox directory, and `target/` and `godot/bin/` via cargo).
"""

from __future__ import annotations

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WINDOWS = os.name == "nt"
GODOT_CONFIG = ROOT / "scripts" / "godot-version.json"
# A cargo or Godot invocation that never returns must fail the run, not hold
# the CI runner to its six-hour cap. Green builds here take 1-3 minutes.
RUN_TIMEOUT_S = 1800.0
# A single CLI call is a short JSON-RPC round trip; a hung client fails the step.
CLI_TIMEOUT_S = 60.0
PIPE_TIMEOUT_S = 10.0
# Cargo and Godot colourise through a pipe; a captured error should be
# readable in a job log (the same strip gut-check applies).
_ANSI = re.compile("\x1b\\[[0-9;?]*[A-Za-z]")


def strip_ansi(text: str) -> str:
    return _ANSI.sub("", text)
SECRET = "smoke-secret"
READY_TIMEOUT_S = 60.0
# One real-display launch may sit on a slow software rasterizer; 120 s is the
# per-launch bound, not the whole step's.
RENDERER_TIMEOUT_S = 120.0
# The drivers the engine can report from its startup `[renderer]` line. `dummy`
# is deliberately absent: a headless launch reporting it is a failed check, not
# a pass.
KNOWN_RENDERER_DRIVERS = ("vulkan", "d3d12", "opengl3", "opengl3_angle", "opengl3_es")

# Written into the sandbox and run inside a pane for the Windows process-hardening
# check. It drops SeDebugPrivilege first: a normal pane process does not have it
# enabled, and an enabled privilege opens any process regardless of its DACL
# (that is an elevated debugger, not a pane). It prints the token SID and the
# privilege state so a CI failure says which opener was used.
WINDOWS_HARDENING_PROBE = r'''
import ctypes
import sys
from ctypes import wintypes

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)

kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
kernel32.CloseHandle.argtypes = (wintypes.HANDLE,)
kernel32.GetCurrentProcess.restype = wintypes.HANDLE
kernel32.LocalFree.argtypes = (wintypes.HLOCAL,)
kernel32.LocalFree.restype = wintypes.HLOCAL
advapi32.OpenProcessToken.argtypes = (
    wintypes.HANDLE,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.HANDLE),
)
advapi32.GetTokenInformation.argtypes = (
    wintypes.HANDLE,
    ctypes.c_int,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.POINTER(wintypes.DWORD),
)
advapi32.LookupPrivilegeValueW.argtypes = (
    wintypes.LPCWSTR,
    wintypes.LPCWSTR,
    ctypes.POINTER(ctypes.c_uint64),
)
advapi32.AdjustTokenPrivileges.argtypes = (
    wintypes.HANDLE,
    wintypes.BOOL,
    ctypes.c_void_p,
    wintypes.DWORD,
    ctypes.c_void_p,
    ctypes.POINTER(wintypes.DWORD),
)
advapi32.ConvertSidToStringSidW.argtypes = (
    ctypes.c_void_p,
    ctypes.POINTER(wintypes.LPWSTR),
)

TOKEN_QUERY = 0x0008
TOKEN_ADJUST_PRIVILEGES = 0x0020
TOKEN_USER = 1
TOKEN_PRIVILEGES = 3
SE_PRIVILEGE_ENABLED = 0x00000002
ERROR_NOT_ALL_ASSIGNED = 1300


def token_sid(token):
    needed = wintypes.DWORD()
    advapi32.GetTokenInformation(token, TOKEN_USER, None, 0, ctypes.byref(needed))
    if not needed.value:
        return "?"
    buf = (ctypes.c_ubyte * needed.value)()
    if not advapi32.GetTokenInformation(
        token, TOKEN_USER, buf, needed.value, ctypes.byref(needed)
    ):
        return "?"
    sid = ctypes.cast(buf, ctypes.POINTER(ctypes.c_void_p))[0]
    text = wintypes.LPWSTR()
    if not advapi32.ConvertSidToStringSidW(sid, ctypes.byref(text)):
        return "?"
    try:
        return text.value or "?"
    finally:
        kernel32.LocalFree(ctypes.cast(text, ctypes.c_void_p))


def privilege_state(token, luid):
    needed = wintypes.DWORD()
    advapi32.GetTokenInformation(token, TOKEN_PRIVILEGES, None, 0, ctypes.byref(needed))
    if not needed.value:
        return "UNKNOWN"
    buf = (ctypes.c_ubyte * needed.value)()
    if not advapi32.GetTokenInformation(
        token, TOKEN_PRIVILEGES, buf, needed.value, ctypes.byref(needed)
    ):
        return "UNKNOWN"
    count = int.from_bytes(bytes(buf[0:4]), "little")
    for index in range(count):
        offset = 4 + index * 12
        if offset + 12 > len(buf):
            break
        if int.from_bytes(bytes(buf[offset:offset + 8]), "little") == luid:
            attributes = int.from_bytes(bytes(buf[offset + 8:offset + 12]), "little")
            return "ENABLED" if attributes & SE_PRIVILEGE_ENABLED else "DISABLED"
    return "ABSENT"


def drop_debug_privilege(token):
    luid = ctypes.c_uint64()
    if not advapi32.LookupPrivilegeValueW(None, "SeDebugPrivilege", ctypes.byref(luid)):
        return "UNKNOWN"
    before = privilege_state(token, luid.value)
    state = (ctypes.c_ubyte * 16)()
    state[0:4] = (1).to_bytes(4, "little")
    state[4:12] = luid.value.to_bytes(8, "little")
    state[12:16] = (0).to_bytes(4, "little")
    if not advapi32.AdjustTokenPrivileges(token, False, state, 0, None, None):
        return before + "->FAILED"
    after = "ABSENT" if ctypes.get_last_error() == ERROR_NOT_ALL_ASSIGNED else "DISABLED"
    return before + "->" + after


def try_open(pid, access):
    handle = kernel32.OpenProcess(access, False, pid)
    if not handle:
        return False
    kernel32.CloseHandle(handle)
    return True


pid = int(sys.argv[1])
label = sys.argv[2]

token = wintypes.HANDLE()
if advapi32.OpenProcessToken(
    kernel32.GetCurrentProcess(),
    TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES,
    ctypes.byref(token),
):
    print(label + "_TOKEN=" + token_sid(token), flush=True)
    print(label + "_DEBUG_PRIV=" + drop_debug_privilege(token), flush=True)
    kernel32.CloseHandle(token)
else:
    print(label + "_TOKEN=?", flush=True)
    print(label + "_DEBUG_PRIV=UNKNOWN", flush=True)

print(label + "_VM_READ=" + ("ALLOWED" if try_open(pid, 0x0010) else "DENIED"), flush=True)
print(label + "_QUERY=" + ("YES" if try_open(pid, 0x1000) else "NO"), flush=True)
print(label + "_TERMINATE=" + ("YES" if try_open(pid, 0x0001) else "NO"), flush=True)
'''



class SmokeFailure(Exception):
    """A step failed; the message is the report."""


def godot_pin() -> str:
    """The engine version pinned in scripts/godot-version.json."""
    try:
        data = json.loads(GODOT_CONFIG.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SmokeFailure(f"{GODOT_CONFIG} is unreadable: {exc}") from exc
    version = data.get("version") if isinstance(data, dict) else None
    if not isinstance(version, str) or not version:
        raise SmokeFailure(f"{GODOT_CONFIG} has no 'version' string")
    return version


def _godot_is_executable(path: str) -> bool:
    """Executable check that also works where X_OK is not meaningful (Windows)."""
    if WINDOWS:
        return os.path.isfile(path)
    return os.access(path, os.X_OK)


def _godot_binary_version(binary: str) -> str:
    """First whitespace-delimited token of `--version`, as godot-select reads it."""
    try:
        proc = subprocess.run(
            [binary, "--version"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    if proc.returncode != 0:
        return ""
    lines = proc.stdout.splitlines()
    line = lines[0].strip() if lines else ""
    tokens = line.split()
    return tokens[0] if tokens else ""


def _godot_install_recipe(pin: str, home: Path) -> str:
    dest = f"{home}/.local/opt/godot-{pin}"
    return (
        f"  install the pinned editor: scripts/install-godot editor --dest \"{dest}\"\n"
        f"  then export GODOT=\"{dest}/godot\" (or add that directory to PATH)"
    )


def select_godot(pin: str, env: dict[str, str], path_value: str, home: Path) -> str:
    """Resolve the Godot binary for the pin, mirroring scripts/godot-select.

    Explicit GODOT is validated, a matching `godot` on PATH is used, and a
    mismatched PATH binary falls back to $HOME/.local/opt/godot-<pin>/. When
    no matching binary exists this fails fast with the install recipe
    (BUILD-373).
    """

    def matches(version: str) -> bool:
        return version == pin or version.startswith(pin + ".")

    recipe = _godot_install_recipe(pin, home)
    explicit = env.get("GODOT", "")
    if explicit:
        if not _godot_is_executable(explicit):
            raise SmokeFailure(
                f"GODOT={explicit} is not executable; the repository pins Godot {pin}\n"
                + recipe
            )
        version = _godot_binary_version(explicit)
        if not version or not matches(version):
            raise SmokeFailure(
                f"GODOT={explicit} reports '{version or 'no version'}'; "
                f"the repository pins Godot {pin}\n" + recipe
            )
        return explicit

    path_bin = shutil.which("godot", path=path_value)
    path_version = ""
    if path_bin:
        path_version = _godot_binary_version(path_bin)
        if path_version and matches(path_version):
            return path_bin

    if home:
        opt_dir = home / ".local" / "opt" / f"godot-{pin}"
        candidates: list[Path] = []
        if opt_dir.is_dir():
            candidates.extend(
                opt_dir / name
                for name in (
                    "godot",
                    "godot.exe",
                    "Godot.app/Contents/MacOS/Godot",
                    "Godot.app/Contents/MacOS/godot",
                )
            )
            candidates.extend(sorted(opt_dir.glob("Godot_v*")))
        for candidate in candidates:
            if not candidate.is_file() or not _godot_is_executable(str(candidate)):
                continue
            version = _godot_binary_version(str(candidate))
            if version and matches(version):
                origin = (
                    f"godot on PATH ({path_bin}) reports {path_version or 'no version'}; "
                    if path_bin
                    else ""
                )
                print(
                    f"smoke_pane_api: {origin}using pinned Godot {pin} at {candidate}",
                    file=sys.stderr,
                )
                return str(candidate)

    if path_bin:
        raise SmokeFailure(
            f"godot on PATH ({path_bin}) reports {path_version or 'no version'}; "
            f"the repository pins Godot {pin}\n" + recipe
        )
    raise SmokeFailure(
        f"no Godot on PATH and no pinned Godot {pin} in "
        f"{home}/.local/opt/godot-{pin}\n" + recipe
    )


def software_markers() -> list[str]:
    """`RendererInfo.SOFTWARE_MARKERS`, read from its owner.

    A Python copy would pass while the shipped detector drifted. A missing or
    empty array raises instead of yielding `[]` (which would make every adapter
    hardware and quietly pass the software half).
    """
    path = ROOT / "godot" / "scenes" / "ui" / "renderer_info.gd"
    text = path.read_text(encoding="utf-8")
    match = re.search(r"const SOFTWARE_MARKERS := \[(.*?)\]", text, re.S)
    if not match:
        raise SmokeFailure(f"{path} has no SOFTWARE_MARKERS array")
    markers = [m.lower() for m in re.findall(r'"([^"]+)"', match.group(1))]
    if not markers:
        raise SmokeFailure(f"{path} has an empty SOFTWARE_MARKERS array")
    return markers


class Smoke:
    def __init__(self) -> None:
        self.step = "boot"
        self.tmp = Path(tempfile.mkdtemp(prefix="gpty-smoke-"))
        # A per-run endpoint name: the event listener derives its own endpoint
        # from this one, so both are private to this process.
        self.control = (
            rf"\\.\pipe\gpty-smoke-{os.getpid()}"
            if WINDOWS
            else str(self.tmp / "gpty.sock")
        )
        # Mirrors `transport::default_event_socket_path()`: the listener is
        # named after the control endpoint, with `.sock` swapped for
        # `-events.sock` and the suffix appended when there is none (Windows
        # pipes).
        if self.control.endswith(".sock"):
            self.events = self.control[: -len(".sock")] + "-events.sock"
        else:
            self.events = self.control + "-events"
        self.godot_log = self.tmp / "godot.log"
        # `--log-file` moves Godot's own engine log out of the user profile.
        # Diagnostics must read it: with the flag, stdout carries only the
        # engine header and GDExtension warnings, so a crash tail taken from
        # the stdout capture alone names nothing.
        self.engine_log = self.tmp / "godot-engine.log"
        self.gui: subprocess.Popen | None = None
        self.cli_bin = ROOT / "target" / "debug" / ("gpty.exe" if WINDOWS else "gpty")
        self.godot = select_godot(
            godot_pin(),
            dict(os.environ),
            os.environ.get("PATH", ""),
            Path(os.environ.get("HOME") or os.path.expanduser("~")),
        )
        self.env = dict(os.environ)
        self.env["GPTY_SOCKET"] = self.control
        self.env["GPTY_SECRET"] = SECRET
        # The stores and the history database on every platform: `user://` is
        # not env-redirectable on Windows, so the seam is a path the app reads
        # rather than a directory Godot resolves. Created before launch because
        # the history database is opened by the first pane.
        user_dir = self.tmp / "user"
        user_dir.mkdir()
        self.env["GPTY_TEST_USER_DIR"] = str(user_dir)
        if WINDOWS:
            # Godot still writes its engine log to the real user directory
            # unless `--log-file` is given (see launch), and the Rust state and
            # data directories read these directly.
            for name in ("localappdata", "roaming"):
                (self.tmp / name).mkdir()
            self.env["LOCALAPPDATA"] = str(self.tmp / "localappdata")
            self.env["APPDATA"] = str(self.tmp / "roaming")
        else:
            self.env["XDG_DATA_HOME"] = str(self.tmp / "data")
            # The plugin store lives in the state directory; sandbox it too, so
            # the seeded record (and anything the GUI writes) never touches the
            # developer's real store.
            self.env["XDG_STATE_HOME"] = str(self.tmp / "state")

    # ── Reporting ─────────────────────────────────────────────────────

    def enter(self, step: str) -> None:
        self.step = step
        print(f"== {step}", flush=True)

    def fail(self, what: str, got: object = None) -> None:
        detail = f" (got: {got!r})" if got is not None else ""
        raise SmokeFailure(f"{what}{detail}")

    def require(self, condition: bool, what: str, got: object = None) -> None:
        if not condition:
            self.fail(what, got)

    # ── CLI ───────────────────────────────────────────────────────────

    def cli_run(self, *args: str) -> tuple[int, dict, str]:
        """Run the CLI; return `(exit status, parsed stdout, failure detail)`.

        Stdout is parsed even on a failed exit: `--json` prints the JSON-RPC
        error envelope before it fails, and that envelope — not a lost status
        — is what a probe asserts on.
        """
        try:
            proc = subprocess.run(
                [str(self.cli_bin), *args],
                capture_output=True,
                text=True,
                env=self.env,
                timeout=CLI_TIMEOUT_S,
            )
        except subprocess.TimeoutExpired:
            self.fail(
                f"`gpty {' '.join(args)}` did not finish in {CLI_TIMEOUT_S:.0f}s"
            )
            raise  # unreachable
        payload: dict = {}
        if proc.stdout.strip():
            try:
                loaded = json.loads(proc.stdout)
            except json.JSONDecodeError:
                loaded = None
            if isinstance(loaded, dict):
                payload = loaded
        return proc.returncode, payload, (proc.stderr or proc.stdout).strip()

    def cli(self, *args: str, check: bool = True) -> dict:
        """Run the CLI and return its JSON response.

        `check=False` returns whatever JSON stdout held even on a failed exit
        (usually the `--json` error envelope); use `cli_run` when the status
        itself is under test.
        """
        code, payload, detail = self.cli_run(*args)
        if code != 0:
            if not check:
                return payload
            self.fail(
                f"`gpty {' '.join(args)}` exited {code} (0x{code & 0xFFFFFFFF:08X})",
                detail[:300],
            )
        if not payload:
            self.fail(f"`gpty {' '.join(args)}` did not print JSON", detail[:300])
        return payload

    def result(self, payload: dict, what: str) -> dict:
        result = payload.get("result")
        if not isinstance(result, dict):
            self.fail(f"{what} must answer a result object", payload)
        return result

    # ── Diagnostics ───────────────────────────────────────────────────
    # Failure-time evidence, kept permanently: the Windows-only failures so
    # far have been races between what pane-read shows (raw grid bytes) and
    # what pane-wait scans (committed lines), and the shape below
    # distinguishes late arrival (idle_ms ~0: the bytes just landed) from a
    # line the parser never committed (idle_ms ~= the wait's own duration,
    # and a fresh short wait still misses). Every wait failure path calls it.

    def diag(self, pane_id: str, pattern: str | None = None) -> dict:
        """Failure-time evidence that never raises over the real failure."""
        diag: dict = {}
        status: dict = {}
        try:
            code, payload, detail = self.cli_run("pane-status", pane_id, "--json")
            result = payload.get("result") if isinstance(payload, dict) else None
            if isinstance(result, dict):
                status = result
            else:
                diag["status_error"] = detail or f"exit {code}"
        except Exception as exc:
            diag["status_error"] = str(exc)
        tail: list[str] = []
        try:
            code, payload, detail = self.cli_run(
                "pane-read", pane_id, "--lines", "50", "--json"
            )
            result = payload.get("result") if isinstance(payload, dict) else None
            text = str(result.get("text", "")) if isinstance(result, dict) else ""
            tail = text.splitlines()[-15:]
            if not isinstance(result, dict) and (detail or code):
                diag["read_error"] = detail or f"exit {code}"
        except Exception as exc:
            diag["read_error"] = str(exc)
        try:
            idle_ms = int(status.get("idle_ms") or 0)
        except (TypeError, ValueError):
            idle_ms = 0
        diag.update(
            {
                "idle_ms": idle_ms,
                "echo_reached": any(("%i" in line or "%s" in line) for line in tail),
                "pane_tail": tail,
            }
        )
        if pattern is not None:
            try:
                code, payload, detail = self.cli_run(
                    "pane-wait",
                    pane_id,
                    "--pattern",
                    pattern,
                    "--timeout-ms",
                    "2000",
                    "--json",
                )
                result = payload.get("result") if isinstance(payload, dict) else None
                if isinstance(result, dict):
                    diag["fresh_wait"] = result
                else:
                    diag["fresh_wait"] = {"error": detail or f"exit {code}"}
            except Exception as exc:
                diag["fresh_wait"] = {"error": str(exc)}
        return diag

    def _pipe_readline(
        self, raw, deadline: float, what: str
    ) -> bytes:
        """Read one line from a Windows named pipe under a wall-clock deadline."""
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            self.fail(f"{what} did not answer within {PIPE_TIMEOUT_S:.0f}s")
        result: list[bytes] = []
        error: list[BaseException] = []

        def reader() -> None:
            try:
                result.append(raw.readline())
            except BaseException as exc:  # surfaced on the caller thread
                error.append(exc)

        thread = threading.Thread(target=reader, daemon=True)
        thread.start()
        thread.join(remaining)
        if thread.is_alive():
            abandoned = getattr(self, "_abandoned_pipes", None)
            if abandoned is None:
                abandoned = []
                self._abandoned_pipes = abandoned
            abandoned.append((raw, what))
            self.fail(f"{what} did not answer within {PIPE_TIMEOUT_S:.0f}s")
        if error:
            raise error[0]
        return result[0] if result else b""

    def _close_pipe(self, raw) -> None:
        """Close a pipe unless a timed-out reader thread still owns it."""
        if any(raw is entry[0] for entry in getattr(self, "_abandoned_pipes", ())):
            return
        raw.close()

    # ── Event listener ────────────────────────────────────────────────

    def event_rpc(self, method: str, params: dict | None = None) -> dict:
        """One line-delimited JSON-RPC call on the event listener."""
        request = (
            json.dumps(
                {"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}
            )
            + "\n"
        ).encode()
        if WINDOWS:
            # Named pipes take the same open() the POSIX path uses, so the
            # framing (a JSON line each way) is identical on both.
            raw = open(self.events, "r+b", buffering=0)  # noqa: SIM115 - closed below
            try:
                raw.write(request)
                data = b""
                deadline = time.monotonic() + PIPE_TIMEOUT_S
                while not data.endswith(b"\n"):
                    chunk = self._pipe_readline(raw, deadline, f"event {method}")
                    if not chunk:
                        break
                    data += chunk
            finally:
                self._close_pipe(raw)
        else:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
                conn.settimeout(PIPE_TIMEOUT_S)
                conn.connect(self.events)
                conn.sendall(request)
                data = b""
                while not data.endswith(b"\n"):
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    data += chunk
        try:
            return json.loads(data.decode())
        except json.JSONDecodeError:
            self.fail(f"event {method} did not answer JSON", data[:300])
            raise  # unreachable

    def control_rpc(self, method: str, params, request_id: int = 1) -> dict:
        """One line-delimited JSON-RPC call on the control socket.

        `params` is sent exactly as given, so a test can send a shape the typed
        CLI cannot build - the malformed-params step below does.
        """
        request = (
            json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": request_id,
                    "method": method,
                    "params": params,
                    "gpty_secret": SECRET,
                }
            )
            + "\n"
        ).encode()
        if WINDOWS:
            raw = open(self.control, "r+b", buffering=0)  # noqa: SIM115 - closed below
            try:
                raw.write(request)
                data = b""
                deadline = time.monotonic() + PIPE_TIMEOUT_S
                while not data.endswith(b"\n"):
                    chunk = self._pipe_readline(raw, deadline, f"control {method}")
                    if not chunk:
                        break
                    data += chunk
            finally:
                self._close_pipe(raw)
        else:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
                conn.settimeout(PIPE_TIMEOUT_S)
                conn.connect(self.control)
                conn.sendall(request)
                data = b""
                while not data.endswith(b"\n"):
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    data += chunk
        try:
            return json.loads(data.decode())
        except json.JSONDecodeError:
            self.fail(f"control {method} did not answer JSON", data[:300])
            raise  # unreachable

    def malformed_params(self) -> None:
        """A non-object `params` is refused, and the requests around it still answer.

        The audit's batch-loss defect: the GUI drain parsed each request's
        `params` and handed a non-object straight to a typed handler, whose call
        error aborted the poll function - every request already taken off the
        Rust queue behind it went unanswered, and each caller waited out its own
        timeout. The server refuses the value before it is queued now, so the
        client gets a JSON-RPC error and the batch keeps its shape.

        A valid request goes before and after the bad one on purpose: a refusal
        that swallowed the queue would fail here, at the step that caused it,
        instead of at some later pane call that looks unrelated.
        """
        self.enter("malformed params")
        before = self.control_rpc("listPanes", {}, request_id=1)
        self.require("result" in before, "a well-formed request must answer", before)

        bad = self.control_rpc("listPanes", [1, 2], request_id=2)
        error = bad.get("error") or {}
        self.require(
            int(error.get("code") or 0) == -32602,
            "a non-object params must be refused as invalid params",
            bad,
        )
        self.require(
            "params" in str(error.get("message", "")),
            "the refusal must name params",
            bad,
        )

        after = self.control_rpc("listPanes", {}, request_id=3)
        self.require(
            "result" in after,
            "the request after the bad one must still be served",
            after,
        )

    def handler_errors_are_flat_sentences(self) -> None:
        """A handler's refusal is its own sentence, not a stringified envelope.

        Every error a GDScript handler raised used to travel as the whole
        `{"error": {...}}` document stringified into the JSON-RPC message, so
        `pane-read` on a missing pane printed a nested blob instead of naming
        the pane. The drain loop now sends the flat error object and the Rust
        edge builds the JSON-RPC error from it. The code says which kind of
        refusal it is: -32602 for a value the request named, -32000 for app
        state the request named correctly.
        """
        self.enter("handler error shape")
        bad = self.control_rpc("paneRead", {"pane_id": "nosuchpane", "lines": 50})
        error = bad.get("error") or {}
        self.require(
            int(error.get("code") or 0) == -32000,
            "a handler refusal keeps its application code",
            bad,
        )
        self.require(
            str(error.get("message", "")) == "Pane 'nosuchpane' not found",
            "the message must be the handler's sentence, not a nested JSON blob",
            bad,
        )
        # A value the request named is the other half of the same contract:
        # still a flat sentence, but -32602 so a script can tell "fix the call"
        # from "the app refused".
        bad_param = self.control_rpc("paneRead", {"pane_id": ""})
        bad_param_error = bad_param.get("error") or {}
        self.require(
            int(bad_param_error.get("code") or 0) == -32602,
            "a missing required value must be refused as invalid params",
            bad_param,
        )
        self.require(
            str(bad_param_error.get("message", "")) == "Pane target required",
            "the bad-param refusal must be the handler's own sentence",
            bad_param,
        )
        code, _payload, detail = self.cli_run("pane-read", "nosuchpane")
        self.require(code != 0, "a refused pane-read must exit non-zero", detail)
        self.require(
            "rpc error -32000: Pane 'nosuchpane' not found" in detail,
            "the CLI must print the handler's sentence, not a JSON blob",
            detail,
        )

    def split_direction(self) -> None:
        """`new-pane --split top` places the pane above the largest tile.

        The flag was advertised and had no effect: the new tile landed on the
        largest pane's right edge whatever the side. `list-panes` exposes the
        grid rect, so the placement is checked against the layout itself
        rather than a screenshot.
        """
        self.enter("new-pane --split top")
        before = self.result(self.cli("list-panes", "--json"), "list-panes")
        panes = before.get("panes") or []
        if not panes:
            # A first run has no workspace and no pane; the first pane creates
            # the "Default" workspace. Seed the tile this step splits through
            # the same public API, then wait for the listing (the spawn answer
            # can precede the child, but the tile is in the list synchronously).
            self.result(
                self.cli("new-pane", "-t", "terminal", "--json"),
                "new-pane (seed)",
            )
            for _ in range(20):
                before = self.result(self.cli("list-panes", "--json"), "list-panes")
                panes = before.get("panes") or []
                if panes:
                    break
                time.sleep(0.1)
        self.require(bool(panes), "the workspace must hold a pane to split", before)

        def rect(pane) -> dict[str, int]:
            if not isinstance(pane, dict):
                self.fail("list-panes must return pane objects", pane)
            values: dict[str, int] = {}
            for key in ("row", "col", "rspan", "cspan"):
                try:
                    values[key] = int(pane.get(key))
                except (TypeError, ValueError):
                    self.fail(
                        f"list-panes pane {pane.get('id', '?')} has no integer {key}",
                        pane,
                    )
            return values

        for pane in panes:
            rect(pane)
        target = max(panes, key=lambda p: rect(p)["cspan"] * rect(p)["rspan"])
        target_rect = rect(target)
        self.require(
            target_rect["rspan"] >= 2,
            "the split target must be at least two rows tall to prove a top-half split",
            target,
        )
        payload = self.result(
            self.cli("new-pane", "-t", "code_viewer", "--split", "top", "--json"),
            "new-pane --split top",
        )
        new_id = str(payload.get("pane_id", ""))
        after = self.result(self.cli("list-panes", "--json"), "list-panes")
        placed = next((p for p in after.get("panes") or [] if p.get("id") == new_id), None)
        self.require(placed is not None, "the new pane must be listed", after)
        placed_rect = rect(placed)
        half = target_rect["rspan"] // 2
        self.require(
            placed_rect["row"] == target_rect["row"]
            and placed_rect["rspan"] == target_rect["rspan"] - half
            and placed_rect["col"] == target_rect["col"]
            and placed_rect["cspan"] == target_rect["cspan"],
            "the new pane must occupy the top half of the target, not its right edge",
            {"target": target, "placed": placed},
        )
        self.cli("kill-pane", new_id)

    def new_pane_command(self) -> None:
        """`new-pane --command` is a command LINE, run through the shell.

        The flag was documented as a command line and implemented as the
        pane's *program*: `-c "echo hi"` answered a `pane_id` over a child that
        never started (`pane-status` read `pid: null`, `pane-read` was empty).
        A two-command line proves both halves reach the shell that runs it.
        """
        self.enter("new-pane --command")
        # `;` separates commands in a POSIX shell, `&` in cmd.exe — the pane
        # runs whatever the configured shell is.
        separator = "&" if os.name == "nt" else ";"
        line = f"echo SMOKE_NP_ONE{separator} echo SMOKE_NP_TWO"
        payload = self.result(
            self.cli("new-pane", "-t", "terminal", "--command", line, "--json"),
            "new-pane --command",
        )
        pane_id = str(payload.get("pane_id", ""))
        self.require(bool(pane_id), "new-pane --command must answer a pane", payload)
        self.require(
            self.wait_for_output(pane_id, "SMOKE_NP_TWO").get("matched") is True,
            "a two-command line must run in the new pane", payload,
        )
        text = self.read_pane(pane_id)
        self.require(
            "SMOKE_NP_ONE" in text and "SMOKE_NP_TWO" in text,
            "every command of the line must reach the pane, not just the last",
            text[-400:],
        )
        self.cli("kill-pane", pane_id)

    def new_pane_launch(self) -> None:
        """A tile's `launch` line is a shell line run through the configured shell.

        The profile/layout spelling for a portable startup command: the tile
        carries one line and the spawn expands it with the user's own shell
        (`-c`, `/c` on cmd.exe). `--setting` is the closed table Pane Settings
        writes, so this is the same door a user's field goes through.
        """
        self.enter("new-pane --setting launch")
        separator = "&" if os.name == "nt" else ";"
        line = f"echo SMOKE_LAUNCH_ONE{separator} echo SMOKE_LAUNCH_TWO"
        payload = self.result(
            self.cli(
                "new-pane", "-t", "terminal", "--setting", "launch=" + line, "--json"
            ),
            "new-pane --setting launch",
        )
        pane_id = str(payload.get("pane_id", ""))
        self.require(bool(pane_id), "new-pane must answer a pane", payload)
        self.require(
            (payload.get("settings") or {}).get("launch") == line,
            "the answer must read the launch line back",
            payload,
        )
        self.require(
            self.wait_for_output(pane_id, "SMOKE_LAUNCH_TWO").get("matched") is True,
            "a launch line must run in the new pane",
            payload,
        )
        text = self.read_pane(pane_id)
        self.require(
            "SMOKE_LAUNCH_ONE" in text and "SMOKE_LAUNCH_TWO" in text,
            "every command of the line must reach the pane",
            text[-400:],
        )
        cleared = self.result(
            self.cli("pane-set", pane_id, "--setting", "launch=", "--json"),
            "pane-set (clear launch)",
        )
        self.require(
            "launch" not in (cleared.get("settings") or {}),
            "clearing the launch line must drop it from the saved tile",
            cleared,
        )
        self.cli("kill-pane", pane_id)

    def subscribe(self) -> str:
        """Wait for the event listener, then subscribe to it.

        The listener is started by the first terminal spawn, so the endpoint may
        not exist yet: a connection refused means "not up yet", anything else is
        a failure.
        """
        deadline = time.monotonic() + 30.0
        while time.monotonic() < deadline:
            try:
                payload = self.event_rpc("subscribe")
            except OSError:
                time.sleep(0.3)
                continue
            subscribed = self.result(payload, "subscribe").get("subscription_id")
            self.require(subscribed is not None, "subscribe must return a subscription id", payload)
            return str(subscribed)
        self.fail("the event listener never accepted a connection", self.events)
        raise  # unreachable

    # ── Lifecycle ─────────────────────────────────────────────────────

    def build(self) -> None:
        self.enter("build")
        self.run(["cargo", "build", "-p", "gpty-gdext", "-p", "gpty", "--quiet"], cwd=ROOT)
        self.require(self.cli_bin.exists(), f"the CLI was not built at {self.cli_bin}")
        # The editor looks up the library under the name in gpty.gdextension.
        bin_dir = ROOT / "godot" / "bin"
        bin_dir.mkdir(parents=True, exist_ok=True)
        if WINDOWS:
            shutil.copyfile(
                ROOT / "target" / "debug" / "gpty_gdext.dll",
                bin_dir / "gpty_gdext.windows.x86_64.dll",
            )
            # The GDExtension imports the FFmpeg DLLs, and Windows searches the
            # DLL's own directory before PATH. Copy them beside it - the layout
            # the release bundle ships - instead of depending on a vcpkg PATH
            # entry that a cold CI cache or a local shell may not have.
            ffmpeg_dir = os.environ.get("FFMPEG_DIR", "")
            dll_dir = (
                Path(ffmpeg_dir) / "bin"
                if ffmpeg_dir
                else ROOT / "dist" / "ffmpeg" / "windows-x86_64" / "bin"
            )
            dlls = sorted(dll_dir.glob("*.dll")) if dll_dir.is_dir() else []
            self.require(
                bool(dlls),
                f"no FFmpeg DLLs in {dll_dir} — run ./scripts/media-deps"
                " (or set FFMPEG_DIR to a prefix with bin/)",
            )
            for dll in dlls:
                shutil.copy2(dll, bin_dir / dll.name)
        else:
            link = bin_dir / "libgpty_gdext.linux.x86_64.so"
            link.unlink(missing_ok=True)
            link.symlink_to(Path("../../target/debug/libgpty_gdext.so"))

    def import_project(self) -> None:
        self.enter("import")
        self.run(
            [
                self.godot,
                "--headless",
                "--log-file",
                str(self.tmp / "godot-import.log"),
                "--path",
                "godot",
                "--import",
            ],
            cwd=ROOT,
        )

    def launch(self) -> None:
        self.enter("launch")
        with self.godot_log.open("w") as log:
            self.gui = subprocess.Popen(
                [
                    self.godot,
                    "--headless",
                    "--log-file",
                    str(self.engine_log),
                    "--path",
                    "godot",
                ],
                cwd=ROOT,
                stdout=log,
                stderr=subprocess.STDOUT,
                env=self.env,
            )
        deadline = time.monotonic() + READY_TIMEOUT_S
        while time.monotonic() < deadline:
            if self.gui.poll() is not None:
                self.fail(f"the GUI exited with {self.gui.returncode} during startup")
            # --no-daemon: a probe must not auto-spawn a second GUI.
            status = self.cli("--no-daemon", "daemon", "status", "--json", check=False)
            if status.get("result", {}).get("version"):
                return
            time.sleep(0.5)
        self.fail(f"the GUI did not become reachable within {READY_TIMEOUT_S:.0f}s")

    def renderer_launch(self, driver: str) -> None:
        """Boot on a real display and assert the startup `[renderer]` line.

        `--headless` selects the dummy renderer, so the fallback chain cannot be
        observed there; this launch is the check. An empty `driver` runs the
        project's own default (Vulkan -> D3D12 -> native OpenGL 3 -> ANGLE).
        """
        label = driver or "default"
        self.enter(f"renderer ({label})")
        engine_log = self.tmp / f"renderer-{label}-engine.log"
        argv = [
            self.godot,
            "--path",
            "godot",
            "--quit-after",
            "180",
            "--log-file",
            str(engine_log),
        ]
        if driver:
            argv += ["--rendering-driver", driver]
        try:
            proc = subprocess.run(
                argv,
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=self.env,
                timeout=RENDERER_TIMEOUT_S,
            )
        except subprocess.TimeoutExpired:
            self.fail(f"the {label} launch did not exit within {RENDERER_TIMEOUT_S:.0f}s")
            raise  # unreachable
        text = strip_ansi((proc.stdout or "") + (proc.stderr or ""))
        if engine_log.exists():
            text += "\n" + strip_ansi(engine_log.read_text(errors="replace"))
        if proc.returncode != 0:
            self.fail(f"the {label} launch exited {proc.returncode}", text[-2000:])
        line = self._renderer_line(text)
        self.require(line, f"the {label} launch printed no [renderer] line", text[-2000:])
        driver_name, rest = line.split(" (", 1)
        method, rest = rest.split(") on ", 1)
        adapter = rest.split(" | ", 1)[0]
        self.require(
            bool(driver_name and method and adapter),
            f"the {label} [renderer] line is incomplete",
            line,
        )
        expected = (driver,) if driver else KNOWN_RENDERER_DRIVERS
        self.require(
            driver_name in expected,
            f"the {label} launch initialized {driver_name}, expected {list(expected)}",
            line,
        )
        if any(marker in adapter.lower() for marker in software_markers()):
            warnings = [
                candidate
                for candidate in text.splitlines()
                if "software rasterizer" in candidate.lower()
            ]
            self.require(
                bool(warnings),
                "a software adapter must earn the software-rasterizer warning",
                text[-2000:],
            )
            # Godot wraps a long adapter name (the ANGLE string on WARP spills
            # onto a second line), so compare the detector's marker rather than
            # the whole `[renderer]` adapter: the warning's quoted name always
            # carries the marker that classified it.
            matched = [marker for marker in software_markers() if marker in adapter.lower()]
            self.require(
                any(marker in candidate.lower() for candidate in warnings for marker in matched),
                "the software-rasterizer warning must name the adapter",
                text[-2000:],
            )
        print(f"[renderer] {label}: {line}", flush=True)

    def _seed_renderer_override(self, env: dict) -> Path:
        """Write the Settings writer's pending `user://override.cfg` into the
        engine's own user directory of `env` (not `GPTY_TEST_USER_DIR` - the
        split is a recorded pitfall) and return its path.
        `renderer_override_launch` seeds the launcher's own environment; the
        restart-boot case seeds the child's, whose store dirs the restart
        wrapper dedicated (`_launch_restart`)."""
        user_root = (
            Path(env.get("APPDATA", ""))
            if WINDOWS
            else Path(env.get("XDG_DATA_HOME", str(Path.home() / ".local" / "share")))
        )
        override_dir = user_root / "godot" / "app_userdata" / "gPTY"
        override_dir.mkdir(parents=True, exist_ok=True)
        override_file = override_dir / "override.cfg"
        override_file.write_text(
            '[rendering]\nrenderer/rendering_method="gl_compatibility"\n',
            encoding="utf-8",
        )
        return override_file

    def renderer_override_launch(self) -> None:
        """Boot with the Settings writer's `user://override.cfg` and no flags.

        GUI-189's Renderer row persists through this file and
        `application/config/project_settings_override`; this is the proof a
        real start-up honours it: the method in the `[renderer]` line must be
        the file's request, with the driver left to the platform's fallback
        chain (which the launches above already exercised).
        """
        self.enter("renderer (override.cfg -> gl_compatibility)")
        override_file = self._seed_renderer_override(self.env)
        engine_log = self.tmp / "renderer-override-engine.log"
        argv = [
            self.godot,
            "--path",
            "godot",
            "--quit-after",
            "180",
            "--log-file",
            str(engine_log),
        ]
        try:
            proc = subprocess.run(
                argv,
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=self.env,
                timeout=RENDERER_TIMEOUT_S,
            )
        except subprocess.TimeoutExpired:
            override_file.unlink(missing_ok=True)
            self.fail("the override launch did not exit within "
                      f"{RENDERER_TIMEOUT_S:.0f}s")
            raise  # unreachable
        override_file.unlink(missing_ok=True)
        text = strip_ansi((proc.stdout or "") + (proc.stderr or ""))
        if engine_log.exists():
            text += "\n" + strip_ansi(engine_log.read_text(errors="replace"))
        if proc.returncode != 0:
            self.fail(f"the override launch exited {proc.returncode}", text[-2000:])
        line = self._renderer_line(text)
        self.require(line, "the override launch printed no [renderer] line", text[-2000:])
        _driver_name, rest = line.split(" (", 1)
        method = rest.split(") on ", 1)[0]
        self.require(
            method == "gl_compatibility",
            "the seeded override.cfg must reach the renderer the window runs",
            line,
        )
        print(f"[renderer] override: {line}", flush=True)

    @staticmethod
    def _renderer_line(text: str) -> str:
        """The startup record, not the warning: it carries ` (method) on `."""
        marker = "[renderer] "
        for line in text.splitlines():
            at = line.find(marker)
            if at < 0:
                continue
            payload = line[at + len(marker):].strip()
            if " (" in payload and ") on " in payload:
                return payload
        return ""

    def second_instance_is_refused(self) -> None:
        """A second GUI must refuse the control endpoint and exit, leaving the first reachable.

        The defect this pins: `IpcServer::serve()` unlinked a live socket (and
        the Windows pipe branch spun on the taken name), so a second instance
        orphaned the running one — both windows up, every CLI command going to
        the newcomer, the older workspace unreachable with no message. The
        trigger was the CLI's one-second readiness probe treating any failure
        as "no GUI", so this is the state a single slow probe produced.
        """
        self.enter("second instance")
        second_log = self.tmp / "godot-second.log"
        with second_log.open("w") as log:
            second = subprocess.Popen(
                [
                    self.godot,
                    "--headless",
                    "--log-file",
                    str(self.tmp / "godot-second-engine.log"),
                    "--path",
                    "godot",
                ],
                cwd=ROOT,
                stdout=log,
                stderr=subprocess.STDOUT,
                env=self.env,
            )
        try:
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline and second.poll() is None:
                time.sleep(0.25)
            self.require(
                second.poll() is not None,
                "a second GUI must exit instead of running without a control endpoint "
                f"(its log tail: {second_log.read_text(errors='replace')[-400:]!r})",
            )
            # The first instance is untouched: it still owns the endpoint and
            # still answers.
            payload = self.cli("--no-daemon", "list-panes", "--json", check=False)
            self.require(
                payload.get("result", {}).get("panes") is not None,
                "the first instance must still answer after the refusal",
                payload,
            )
            text = second_log.read_text(errors="replace")
            self.require(
                "refusing" in text,
                "the second instance must say why it refused in its log",
                text[-400:],
            )
        finally:
            if second.poll() is None:
                second.kill()
                second.wait(timeout=10)

    # Mirror of `Workspace._wait_preamble()`
    # (godot/scenes/terminal/workspace.gd) and the `WAIT` literal in
    # `godot/tests/unit/test_workspace_restart.gd` - the builder shape this
    # case launches must stay the shape that ships.
    RESTART_WAIT = (
        'sleep 1; i=0; while kill -0 "$1" 2>/dev/null; do '
        'i=$((i+1)); if [ "$i" -gt 100 ]; then break; fi; sleep 0.1; done; '
        'shift; exec "$@"'
    )

    def _launch_restart(self, label: str, wait_pid: int,
                        headless: bool = True
                        ) -> tuple[subprocess.Popen, Path, dict]:
        """Start a GUI wrapped exactly like `_restart_now` spawns it: same
        socket env, dedicated store dirs, predecessor-pid wait first. Returns
        the wrapper, its stdout log (engine log at `godot-<label>-engine.log`)
        and the child's environment - the dirs are the child's, so anything
        meant to be pending for its boot must be seeded into them.
        `headless=False` boots the window for real (BUILD-176: under
        `--headless` the dummy renderer makes any `[renderer]` assertion
        vacuous)."""
        def pw_quote(value: str) -> str:
            return value.replace("'", "''")

        log = self.tmp / f"godot-{label}.log"
        engine_log = self.tmp / f"godot-{label}-engine.log"
        child_env = dict(self.env)
        for key, sub in (
            ("GPTY_TEST_USER_DIR", "user"),
            ("XDG_DATA_HOME", "data"),
            ("LOCALAPPDATA", "localappdata"),
        ):
            if key in child_env or sub == "user":
                d = self.tmp / f"{label}-{sub}"
                d.mkdir(parents=True, exist_ok=True)
                child_env[key] = str(d)
        app_args = [self.godot]
        if headless:
            app_args.append("--headless")
        app_args += [
            "--log-file",
            str(engine_log),
            "--path",
            "godot",
            "--",
            "--gpty-restart",
        ]
        if sys.platform == "win32":
            argument_list = ",".join(
                "'%s'" % pw_quote(arg) for arg in app_args[1:]
            )
            line = (
                "Start-Sleep -Milliseconds 1000; "
                "$n = 0; "
                f"while ((Get-Process -Id {wait_pid} -ErrorAction SilentlyContinue) "
                "-and ($n -lt 100)) { Start-Sleep -Milliseconds 100; $n++ }; "
                f"Start-Process -FilePath '{pw_quote(app_args[0])}' "
                f"-ArgumentList {argument_list} "
                f"-RedirectStandardOutput '{pw_quote(str(log))}'"
            )
            argv = [
                "powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                "-Command", line,
            ]
            with open(os.devnull, "w") as sink:
                proc = subprocess.Popen(
                    argv, cwd=ROOT, stdout=sink, stderr=subprocess.STDOUT,
                    env=child_env,
                )
        else:
            argv = ["/bin/sh", "-c", self.RESTART_WAIT, "sh", str(wait_pid)] + app_args
            with log.open("w") as out:
                proc = subprocess.Popen(
                    argv, cwd=ROOT, stdout=out, stderr=subprocess.STDOUT,
                    env=child_env,
                )
        return proc, log, child_env

    def restart_hands_the_socket_over(self) -> None:
        """GUI-190/GUI-231: a restart wrapper waits for its predecessor, then takes the socket.

        The shape this pins is the shipped one: `_restart_command_for` wraps
        the relaunch in a wait on the predecessor pid, because a child that
        boots while the parent is still up restores - and quarantines - the
        parent's live stores (run 47958295558: the Windows child moved the
        parent's `vaults.db` aside mid-write). After the wait, the child's
        `serve_retrying` still covers the socket window itself: a
        `--gpty-restart` launch retries the live-endpoint refusal for ten
        seconds, binds once the predecessor is gone, and past the window
        refuses so two running windows cannot orphan each other. The child
        gets its own store dirs (the parent's are not its business); the
        socket stays shared - that is the point. This is the last case: it
        tears the primary down.
        """
        self.enter("restart handoff")

        def tail(path: Path) -> str:
            try:
                return path.read_text(errors="replace")[-600:]
            except OSError:
                return "<no log>"

        restart, restart_log, _ = self._launch_restart("restart", self.gui.pid)
        adopted = False
        try:
            # (a) The predecessor still listens: the wrapper must WAIT on its
            # pid, and the socket window must not be refused early.
            time.sleep(2.0)
            self.require(
                restart.poll() is None,
                "a restart window must wait for the predecessor instead of refusing it "
                f"(its log tail: {tail(restart_log)!r})",
            )

            # (b) The predecessor goes: the primary GUI must exit gracefully
            # within 20 s of `daemon stop` on every platform. Until the
            # TERM-66 fix (the shutdown quit raising a running-work dialog
            # nothing answers on headless Windows) this case fell back to a
            # kill here, which hid the stall for every prior Windows run.
            self.cli("--no-daemon", "daemon", "stop", "--json", check=False)
            exited = False
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if self.gui.poll() is not None:
                    exited = True
                    break
                time.sleep(0.5)
            self.require(
                exited,
                "the primary GUI must exit within 20 s of daemon stop on "
                "every platform (TERM-66); a stall here is the unanswered "
                "shutdown dialog coming back. Engine log tail: "
                f"{tail(self.engine_log)[-400:]!r}",
            )
            deadline = time.monotonic() + 20
            payload: dict = {}
            while time.monotonic() < deadline:
                payload = self.cli("--no-daemon", "list-panes", "--json", check=False)
                if payload.get("result", {}).get("panes") is not None:
                    break
                time.sleep(0.25)
            self.require(
                payload.get("result", {}).get("panes") is not None,
                "the restart window must take over the socket inside its window "
                f"(its log tail: {tail(restart_log)!r})",
            )
            if sys.platform != "win32":
                # Unix `exec` keeps the wrapper's pid as the GUI; PowerShell
                # `Start-Process` detaches, where the answer above is the
                # liveness proof.
                self.require(
                    restart.poll() is None,
                    "the restarted window must still be running after it took over",
                )
            # Teardown tracks the live process; the old Popen is already gone.
            self.gui = restart
            adopted = True

            # (c) A restart whose predecessor outlives the wait cap reaches
            # serve_retrying's window and is refused past it, leaving the
            # serving window reachable. The events-socket backoff line shares
            # the refusal sentence, so the assertion names the control
            # endpoint specifically.
            #
            # Unix-only, deliberately: on Windows the refused child's stdout
            # lives behind `Start-Process -RedirectStandardOutput` owned by a
            # wrapper we cannot observe (run 47966375260 could not show
            # whether the child even reached its window), and the same
            # refusal sentence is already pinned on Windows by
            # `second_instance_is_refused` (plain launch, same serve path)
            # while `serve_retrying`'s bounded window is pinned by its unit
            # test. The marker's positive leg - wait, then take over - ran
            # green on Windows here at step (b).
            if sys.platform == "win32":
                return
            control = self.env.get("GPTY_SOCKET", "")
            third, third_log, _ = self._launch_restart("restart-refused", restart.pid)
            try:
                deadline = time.monotonic() + 90
                text = ""
                needle = f"listening on {control};"
                while time.monotonic() < deadline:
                    try:
                        text = third_log.read_text(errors="replace")
                    except OSError:
                        text = ""
                    if needle in text:
                        break
                    time.sleep(0.5)
                self.require(
                    needle in text,
                    "the refused restart must name the CONTROL endpoint it was "
                    "refused on in its log (the events-socket backoff does not count)",
                    text[-600:],
                )
                if sys.platform != "win32":
                    exited = False
                    deadline = time.monotonic() + 30
                    while time.monotonic() < deadline:
                        if third.poll() is not None:
                            exited = True
                            break
                        time.sleep(0.5)
                    self.require(
                        exited,
                        "a refused unix restart must exit "
                        f"(its log tail: {tail(third_log)!r})",
                    )
                payload = self.cli("--no-daemon", "list-panes", "--json", check=False)
                self.require(
                    payload.get("result", {}).get("panes") is not None,
                    "the serving window must still answer after a refused restart",
                    payload,
                )
            finally:
                if third.poll() is None:
                    third.kill()
                    third.wait(timeout=10)
        finally:
            if not adopted and restart.poll() is None:
                restart.kill()
                restart.wait(timeout=10)

    def renderer_restart_boot(self) -> None:
        """BUILD-176: a pending renderer override reaches the restarted child.

        The ad-hoc two-process probe of 2026-12-07, automated: a headless
        parent runs while the Settings writer's `override.cfg` is seeded (the
        renderer is pending - the parent never re-reads it), the child is
        launched through the exact shipped restart wrapper but WINDOWED (under
        `--headless` the dummy renderer makes the method line vacuous), the
        parent is stopped, and the child's own `[renderer]` line names the
        override's method. Godot block-buffers stdout under a pipe, so the
        line is read only after the child's clean stop - which the case then
        performs through the same graceful `daemon stop` path TERM-66 fixed.
        """
        self.enter("renderer restart boot")

        def tail(path: Path) -> str:
            try:
                return path.read_text(errors="replace")[-600:]
            except OSError:
                return "<no log>"

        self.launch()
        child, child_log, child_env = self._launch_restart(
            "restart-boot", self.gui.pid, headless=False
        )
        # Seed after the wrapper is up: the restart dirs exist by then, and
        # the child boots only once the parent is gone below - the override
        # is pending for exactly that boot.
        override_file = self._seed_renderer_override(child_env)
        child_engine_log = self.tmp / "godot-restart-boot-engine.log"
        try:
            # The wrapper waits on the predecessor's pid: nothing has asked
            # the parent to leave yet, so the child must not be up.
            time.sleep(2.0)
            if sys.platform != "win32":
                self.require(
                    child.poll() is None,
                    "the restart wrapper must wait on the parent, not boot "
                    f"(its log tail: {tail(child_log)!r})",
                )

            # The parent goes; the wrapper's poll releases and the child
            # boots into the socket window (the headless parent has no panes,
            # so its graceful exit needs no consent here either).
            self.cli("--no-daemon", "daemon", "stop", "--json", check=False)
            exited = False
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if self.gui.poll() is not None:
                    exited = True
                    break
                time.sleep(0.5)
            self.require(
                exited,
                "the parent GUI must exit gracefully on daemon stop "
                f"(its log tail: {tail(self.engine_log)!r})",
            )

            # The child took the endpoint: it is the GUI the CLI now answers.
            deadline = time.monotonic() + 20
            payload: dict = {}
            while time.monotonic() < deadline:
                payload = self.cli("--no-daemon", "list-panes", "--json", check=False)
                if payload.get("result", {}).get("panes") is not None:
                    break
                time.sleep(0.25)
            self.require(
                payload.get("result", {}).get("panes") is not None,
                "the restart child must take over the socket "
                f"(its log tail: {tail(child_log)!r})",
            )

            # Stop the child and wait for it: stdout flushes only on exit.
            # A Windows child was detached by `Start-Process` - the status
            # probe is the handle; a still-live one fails the case, and the
            # renderer step is the job's last socket user.
            self.cli("--no-daemon", "daemon", "stop", "--json", check=False)
            gone = False
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if sys.platform == "win32":
                    status = self.cli(
                        "--no-daemon", "daemon", "status", "--json", check=False
                    )
                    if not status.get("result", {}).get("version"):
                        gone = True
                        break
                elif child.poll() is not None:
                    gone = True
                    break
                time.sleep(0.5)
            self.require(
                gone,
                "the restarted child must exit on daemon stop - its "
                f"[renderer] line flushes with it: {tail(child_log)!r}",
            )

            text = ""
            try:
                text = child_log.read_text(errors="replace")
            except OSError:
                pass
            if child_engine_log.exists():
                text += "\n" + child_engine_log.read_text(errors="replace")
            line = self._renderer_line(strip_ansi(text))
            self.require(
                line,
                "the restarted child must record its renderer at startup "
                f"(its log tail: {tail(child_log)!r})",
            )
            _driver_name, rest = line.split(" (", 1)
            method = rest.split(") on ", 1)[0]
            self.require(
                method == "gl_compatibility",
                "the pending override.cfg must reach the renderer the "
                "restarted window runs",
                line,
            )
            print(f"[renderer] restart-boot: {line}", flush=True)
        finally:
            override_file.unlink(missing_ok=True)
            if self.gui is not None and self.gui.poll() is None:
                self.gui.kill()
                self.gui.wait(timeout=10)
            if sys.platform != "win32" and child.poll() is None:
                child.kill()
                child.wait(timeout=10)
            # The case leaves no live GUI on either platform when it passes;
            # `teardown` must not stop a window that was never its own.
            self.gui = None

    def process_hardening(self, pane_id: str) -> None:
        """A pane's programs must not read the GUI's or a client's environment.

        Linux: the GUI clears `PR_SET_DUMPABLE`, making `/proc/<gui>/environ`
        and `/proc/<gui>/maps` root-owned, so a same-user process in a pane
        gets EACCES (measured 2026-10-29). The pane's own shell is an `exec`ed
        child and must stay dumpable, or its programs cannot be debugged.

        Windows: the GUI installs a process DACL that withholds
        `PROCESS_VM_READ`/`PROCESS_VM_WRITE`/`PROCESS_CREATE_THREAD` from the
        user, so the `OpenProcess` a memory read needs is refused, while
        identity (`PROCESS_QUERY_LIMITED_INFORMATION`, the mask the socket's
        peer check opens a client with) and termination still work.

        A client process holds the same secret while it runs, so a long-lived
        `gpty mcp` is checked the same way on both platforms. macOS is not
        asserted: it exposes the environment to same-user readers through
        `KERN_PROCARGS2` (`ps -E`, `pgrep`) regardless of tracing, and
        SECURITY.md records that gap.
        """
        self.enter("process hardening")
        if WINDOWS:
            self._windows_process_hardening(pane_id)
        elif sys.platform == "linux":
            self._linux_process_hardening(pane_id)
        else:
            print(
                f"  {sys.platform}: no dumpable rule or process DACL - the check is"
                " Linux/Windows-only (the macOS gap is documented in SECURITY.md)",
                flush=True,
            )
            return
        log_text = self.engine_log.read_text(errors="replace")
        self.require(
            "process hardening failed" not in log_text,
            "the GUI must report no process-hardening failure",
            log_text[-500:],
        )

    def _linux_process_hardening(self, pane_id: str) -> None:
        gui = self.gui.pid
        # One injected line, several probes: each marker is printed as an
        # output value, and the done marker is BUILT at shell runtime (the
        # typed line's echo holds `SMOKE_DONE_H5%s`, never `SMOKE_DONE_H57`),
        # so the wait cannot match the command's own echo.
        probe = (
            f"printf 'SMOKE_ENV_READ='; cat /proc/{gui}/environ >/dev/null 2>&1 && echo YES || echo DENIED; "
            f"printf 'SMOKE_SECRET='; cat /proc/{gui}/environ 2>/dev/null | tr '\\000' '\\n' | grep -c '^GPTY_SECRET=' || true; "
            f"printf 'SMOKE_MAPS_READ='; head -c 1 /proc/{gui}/maps >/dev/null 2>&1 && echo YES || echo DENIED; "
            "printf 'SMOKE_PANE_READ='; sh -c 'cat /proc/$PPID/environ >/dev/null 2>&1 && echo YES || echo DENIED'; "
            "printf 'SMOKE_DONE_H5%s\\n' 7"
        )
        self.cli("inject", pane_id, "--text", probe, "--json")
        wait = self.wait_for_output(pane_id, "SMOKE_DONE_H57", timeout_ms=5000)
        if wait.get("matched") is not True:
            self.fail(
                "the hardening probe must reach the pane",
                {"wait": wait, **self.diag(pane_id, "SMOKE_DONE_H57")},
            )
        text = self.read_pane(pane_id, lines=80)
        observed = [
            line
            for line in text.splitlines()
            if line.startswith(
                ("SMOKE_ENV_READ=", "SMOKE_SECRET=", "SMOKE_MAPS_READ=", "SMOKE_PANE_READ=")
            )
        ]
        self.require(
            "SMOKE_ENV_READ=DENIED" in text,
            "a program in a pane must not be able to read the GUI's environment",
            observed,
        )
        self.require(
            "SMOKE_SECRET=0" in text,
            "a program in a pane must not be able to recover GPTY_SECRET",
            observed,
        )
        self.require(
            "SMOKE_MAPS_READ=DENIED" in text,
            "a program in a pane must not be able to read the GUI's memory map",
            observed,
        )
        self.require(
            "SMOKE_PANE_READ=YES" in text,
            "the pane's own shell must stay dumpable, or its programs cannot be debugged",
            observed,
        )

        # A client process holds the secret for as long as it runs. `gpty mcp`
        # is the long-lived one, so a pane program gets a stable target.
        self._with_mcp_client(
            lambda pid: self._inject_linux_client_probe(pane_id, pid),
        )

    def _inject_linux_client_probe(self, pane_id: str, pid: int) -> None:
        self.cli(
            "inject",
            pane_id,
            "--text",
            f"printf 'SMOKE_CLI_ENV_READ='; cat /proc/{pid}/environ >/dev/null 2>&1 && echo YES || echo DENIED; "
            "printf 'SMOKE_DONE_H5%s\\n' 8",
            "--json",
        )
        wait = self.wait_for_output(pane_id, "SMOKE_DONE_H58", timeout_ms=5000)
        if wait.get("matched") is not True:
            self.fail(
                "the CLI-client probe must reach the pane",
                {"wait": wait, **self.diag(pane_id, "SMOKE_DONE_H58")},
            )
        text = self.read_pane(pane_id, lines=80)
        self.require(
            "SMOKE_CLI_ENV_READ=DENIED" in text,
            "a client process must not expose GPTY_SECRET to a program in a pane",
            text.splitlines()[-8:],
        )

    def _windows_process_hardening(self, pane_id: str) -> None:
        probe = self.tmp / "hardening_probe.py"
        probe.write_text(WINDOWS_HARDENING_PROBE.strip() + "\n", encoding="utf-8")
        self._windows_access_probe(pane_id, "the GUI", "SMOKE_WIN", self.gui.pid, probe)
        self._with_mcp_client(
            lambda pid: self._windows_access_probe(
                pane_id, "a client process", "SMOKE_WIN_CLI", pid, probe
            ),
        )

    def _windows_access_probe(
        self, pane_id: str, what: str, label: str, pid: int, probe: Path
    ) -> None:
        """Open `pid` from a pane with three access masks and assert the split.

        `PROCESS_VM_READ` is the right a memory read (the PEB's environment
        block) needs, so a hardened process must refuse it.
        `PROCESS_QUERY_LIMITED_INFORMATION` is what the control socket's peer
        check opens a client with, so a hardened client must keep it or every
        command would be rejected. `PROCESS_TERMINATE` keeps a hung GUI endable
        from Task Manager.

        The probe is a script file rather than a `-c` one-liner: it drops
        `SeDebugPrivilege` before opening (that privilege overrides any process
        DACL, so leaving it on would model an elevated debugger, not a pane) and
        prints the token SID, the privilege state, and the three results, so a
        CI failure says which opener was used. It runs the interpreter that runs
        this harness, so it does not depend on the pane's PATH.
        """
        self.cli(
            "inject",
            pane_id,
            "--text",
            f'"{sys.executable}" "{probe}" {pid} {label}',
            "--json",
        )
        wait = self.wait_for_output(
            pane_id, f"{label}_VM_READ=(DENIED|ALLOWED)", timeout_ms=15000
        )
        if wait.get("matched") is not True:
            self.fail(
                f"the access probe for {what} must reach the pane",
                {"wait": wait, **self.diag(pane_id, f"{label}_VM_READ=")},
            )
        text = self.read_pane(pane_id, lines=120)
        observed = [
            line for line in text.splitlines() if line.startswith(label) and "=" in line
        ]
        self.require(
            f"{label}_VM_READ=DENIED" in text,
            f"{what} must refuse PROCESS_VM_READ from a program in a pane",
            observed,
        )
        self.require(
            f"{label}_QUERY=YES" in text,
            f"{what} must still allow PROCESS_QUERY_LIMITED_INFORMATION",
            observed,
        )
        self.require(
            f"{label}_TERMINATE=YES" in text,
            f"{what} must still be terminable, or a hung GUI cannot be ended",
            observed,
        )
        # Keep the values in the CI log: a green run is the evidence a closed
        # roadmap row cites, and the values are what a pane program would see.
        print(f"  {what}: " + ", ".join(observed), flush=True)

    def _with_mcp_client(self, check) -> None:
        """Run `check(pid)` against a long-lived `gpty mcp` client, then stop it."""
        mcp = subprocess.Popen(
            [str(self.cli_bin), "mcp"],
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            time.sleep(0.5)
            self.require(mcp.poll() is None, "gpty mcp must stay running while stdin is open")
            check(mcp.pid)
        finally:
            mcp.kill()
            mcp.wait(timeout=10)

    def teardown(self) -> None:
        if self.gui is None:
            return
        # A failed build may leave no CLI to ask; the process kill below still
        # has to happen, and a missing binary must not mask the real failure.
        if self.cli_bin.exists():
            self.cli("--no-daemon", "daemon", "stop", "--json", check=False)
        try:
            self.gui.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.gui.kill()
            self.gui.wait(timeout=10)

    # ── Concept seed ──────────────────────────────────────────────────
    # The smoke needs a concept it can trigger from real *output*. The only
    # registration route that exists is the store the GUI reads at startup
    # (`concept toggle` flips a shipped rule, it cannot add one), so it is
    # seeded into the run's user root before launch.

    CONCEPT_NAME = "smoke_concept"
    ## The trigger demands the digit the shell appends at runtime: the typed
    ## line builds `SMOKE_CONCEPT_8K3%s` / `...%i`, which this cannot match, so
    ## only a real output line — the one a ConPTY parser regression stops
    ## committing — can fire the concept.
    CONCEPT_TRIGGER = r"SMOKE_CONCEPT_8K3[0-9]"

    def user_dir(self) -> Path:
        """The run's user root, which the app resolves `user://` through."""
        return Path(self.env["GPTY_TEST_USER_DIR"])

    def seed_concepts(self) -> None:
        path = self.user_dir() / "concepts.json"
        store: dict = {}
        if path.exists():
            try:
                loaded = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    store = loaded
            except (json.JSONDecodeError, UnicodeDecodeError):
                # A hand-broken store reads as empty in the GUI too.
                store = {}
        concepts = store.get("concepts")
        if not isinstance(concepts, list):
            concepts = []
        concepts.append(
            {
                "name": self.CONCEPT_NAME,
                "trigger": self.CONCEPT_TRIGGER,
                "enabled": True,
                "capture_mode": "until_stop",
                "stop_timeout_ms": 400,
                "stop_on_input": True,
                "actions": [{"target": "code_viewer"}],
            }
        )
        store["concepts"] = concepts
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(store), encoding="utf-8")

    # ── Vault registry seed ───────────────────────────────────────────
    # `vaultSearch`/`vaultRead`/`vaultWeight` answer only inside a root the
    # user registered (the user-owned list in `user://vaults.json`, written by
    # the pane settings UI). A harness has no settings UI, so it seeds the
    # store before launch - the same seam this file already uses for concepts
    # and the plugin record. The directory is created here because the GUI
    # reads the store once at startup and pushes it to the native handlers.
    VAULT_PATH = "vault"

    def seed_vault_registry(self) -> None:
        vault = self.tmp / self.VAULT_PATH
        (vault / "notes").mkdir(parents=True, exist_ok=True)
        path = self.user_dir() / "vaults.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"roots": [str(vault)]}), encoding="utf-8")

    # ── Plugin store seed ─────────────────────────────────────────────
    # The profiles migration moved the five tool layouts onto plugin repos, and
    # the GUI reads what `gpty plugin install` recorded in the store (it never
    # parses a manifest). Seeding a record is therefore the whole install as far
    # as the GUI is concerned — the step below proves store -> FFI ->
    # ProfileManager -> profileList/profileLoad live. The state directory is
    # sandboxed (`XDG_STATE_HOME` on Unix, `LOCALAPPDATA` on Windows), so the
    # record lands in the run's temp tree.

    PLUGIN_ID = "godot-pty/smoke-plugin"
    PLUGIN_REVISION = "0123456789abcdef0123456789abcdef01234567"
    PLUGIN_PROFILE = "Smoke Layout"
    PLUGIN_TILE_ID = "smoke-tile"
    # The built-in profile whose tile is a wiki pane on the bundled vault
    # (`@knowledge`): the only vault the socket can reach without a pane-setting
    # write, and what the `pane-view --graph` step draws.
    KNOWLEDGE_PROFILE = "Knowledge Base"
    # The plugin's concept: the record carries it, the static FFI shapes it,
    # and ConceptManager merges it into the set the engine matches with — all
    # proven live below on whichever platform runs the smoke. Its trigger
    # demands a digit the shell appends at runtime, so no echoed input line
    # can match it and the event can only come from real output.
    PLUGIN_CONCEPT = "smoke_plugin_concept"
    PLUGIN_CONCEPT_TRIGGER = "SMOKE_PLUGIN_7Q2[0-9]"

    def state_dir(self) -> Path:
        """gpty's state directory, as `transport::state_dir()` resolves it."""
        if WINDOWS:
            return Path(self.env["LOCALAPPDATA"]) / "gpty"
        return Path(self.env["XDG_STATE_HOME"]) / "gpty"

    def seed_plugin(self) -> None:
        path = self.state_dir() / "plugins.json"
        store: dict = {}
        if path.exists():
            try:
                loaded = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    store = loaded
            except (json.JSONDecodeError, UnicodeDecodeError):
                store = {}
        plugins = store.get("plugins")
        if not isinstance(plugins, list):
            plugins = []
        plugins.append(
            {
                "id": self.PLUGIN_ID,
                "revision": self.PLUGIN_REVISION,
                "enabled": True,
                "installed_at": 0,
                "profiles": [
                    {
                        "name": self.PLUGIN_PROFILE,
                        "tiles": [
                            {
                                "col": 0,
                                "row": 0,
                                "cspan": 60,
                                "rspan": 60,
                                "settings": {
                                    "type": "terminal",
                                    "attachment_id": self.PLUGIN_TILE_ID,
                                    "pane_name": "From a plugin",
                                },
                            }
                        ],
                    }
                ],
                "concepts": [
                    {
                        "name": self.PLUGIN_CONCEPT,
                        "trigger": self.PLUGIN_CONCEPT_TRIGGER,
                        "capture_mode": "single_line",
                    }
                ],
            }
        )
        store["plugins"] = plugins
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(store), encoding="utf-8")

    def log_tail(self, lines: int = 40) -> str:
        """The GUI's own log, plus the stdout capture.

        `--log-file` sends the engine log to `engine_log`; the stdout capture
        then holds only the startup banner and GDExtension `godot_warn!`
        lines. Both are printed so a failure keeps the full picture.
        """
        parts: list[str] = []
        for path, label in (
            (self.engine_log, "engine log"),
            (self.godot_log, "stdout"),
        ):
            try:
                text = path.read_text(errors="replace").splitlines()
            except OSError:
                continue
            if text:
                # A GDExtension that fails to load prints its reason at the
                # start, then every script that uses its classes fails to
                # parse; the tail alone shows the parse errors and hides the
                # cause. Print the head too when the file is long enough that
                # they are different.
                if label == "engine log" and len(text) > lines:
                    parts.append(f"--- {label} (head) ---\n" + "\n".join(text[:20]))
                parts.append(f"--- {label} ---\n" + "\n".join(text[-lines:]))
        return "\n".join(parts) if parts else "(no Godot log)"

    def run(
        self, argv: list[str], cwd: Path | None = None, check: bool = True
    ) -> subprocess.CompletedProcess:
        rendered = " ".join(str(a) for a in argv)
        try:
            proc = subprocess.run(
                argv,
                cwd=cwd,
                capture_output=True,
                text=True,
                env=self.env,
                timeout=RUN_TIMEOUT_S,
            )
        except subprocess.TimeoutExpired:
            self.fail(f"`{rendered}` did not finish in {RUN_TIMEOUT_S:.0f}s")
            raise  # unreachable
        if check and proc.returncode != 0:
            # Whole lines, not the last 300 characters: a failed build's tail is
            # cargo's build-script chatter (`cargo::metadata=` lines) and the
            # error sits above it - measured on windows-smoke, where the
            # character tail named nothing. Colour is stripped for the same
            # reason (the job sets CARGO_TERM_COLOR).
            detail = strip_ansi(proc.stderr or proc.stdout).strip().splitlines()
            self.fail(
                f"`{rendered}` exited {proc.returncode}",
                [f"stderr/stdout tail (last {min(len(detail), 50)} lines):"] + detail[-50:]
                if detail
                else "(no output)",
            )
        return proc

    # ── Pane API ──────────────────────────────────────────────────────

    def wait_for_output(self, pane_id: str, pattern: str, timeout_ms: int = 10000) -> dict:
        payload = self.cli(
            "pane-wait", pane_id, "--pattern", pattern, "--timeout-ms", str(timeout_ms), "--json"
        )
        return self.result(payload, "pane-wait")

    def read_pane(self, pane_id: str, lines: int = 50) -> str:
        payload = self.cli("pane-read", pane_id, "--lines", str(lines), "--json")
        return str(self.result(payload, "pane-read").get("text", ""))

    def pane_count(self) -> int:
        payload = self.cli("list-panes", "--json")
        return int(self.result(payload, "list-panes").get("count", -1))


def main() -> int:
    if "-h" in sys.argv[1:] or "--help" in sys.argv[1:]:
        print(__doc__)
        return 0
    if sys.argv[1:2] != ["--renderer-smoke"] and sys.argv[1:]:
        print(
            f"smoke_pane_api: unknown argument(s): {' '.join(sys.argv[1:])}",
            file=sys.stderr,
        )
        return 2
    smoke = Smoke()
    subscription = None
    try:
        if sys.argv[1:2] == ["--renderer-smoke"]:
            drivers = sys.argv[2:]
            unknown = [
                driver for driver in drivers if driver not in KNOWN_RENDERER_DRIVERS
            ]
            if unknown:
                print(
                    f"FAIL [renderer-smoke]: unknown driver(s) {unknown}; "
                    f"known: {list(KNOWN_RENDERER_DRIVERS)}",
                    file=sys.stderr,
                )
                return 2
            smoke.build()
            smoke.import_project()
            smoke.renderer_launch("")
            for driver in drivers:
                smoke.renderer_launch(driver)
            # GUI-189's startup file: the Settings renderer row writes exactly
            # this `user://override.cfg`, so a real launch must honour it
            # without any command-line flag.
            smoke.renderer_override_launch()
            # BUILD-176: the boot leg - a pending override reaches the window
            # launched through the shipped restart wrapper.
            smoke.renderer_restart_boot()
            print("PASS renderer-smoke")
            return 0
        smoke.build()
        smoke.import_project()
        # The concept store is read at GUI startup, so the seed must land
        # before the launch (and it is restored in teardown).
        smoke.seed_concepts()
        # Same for the plugin store: its records are what the GUI lists as
        # installed-plugin profiles.
        smoke.seed_plugin()
        smoke.seed_vault_registry()
        smoke.launch()

        # ── a second instance must not take the endpoint ──────────────
        smoke.second_instance_is_refused()

        # ── a malformed request must not cost the batch ───────────────
        smoke.malformed_params()

        # ── a handler refusal is a flat sentence ──────────────────────
        smoke.handler_errors_are_flat_sentences()

        # ── Event listener ────────────────────────────────────────────
        smoke.enter("event listener")
        subscription = smoke.subscribe()

        # ── new-pane --split places the pane on the named side ────────
        smoke.split_direction()

        # ── new-pane --command runs a command line, not a program ─────
        smoke.new_pane_command()
        smoke.new_pane_launch()

        # ── new-pane (the default shell for this platform) ─────────────
        smoke.enter("new-pane")
        pane_id = None
        for _ in range(5):
            payload = smoke.cli(
                "new-pane", "-t", "terminal", "--tags", "smoke", "--json", check=False
            )
            if payload.get("result", {}).get("pane_id"):
                pane_id = payload["result"]["pane_id"]
                break
            time.sleep(1.0)
        smoke.require(pane_id is not None, "new-pane must return a pane_id", payload)

        spawn_events = smoke.result(
            smoke.event_rpc("eventsPoll", {"subscription_id": subscription, "limit": 64}),
            "eventsPoll",
        ).get("events", [])
        smoke.require(
            any(e.get("type") == "pane" and e.get("event") == "spawned" for e in spawn_events),
            "eventsPoll must deliver the pane spawn event",
            spawn_events[:3],
        )

        smoke.enter("pane-status (running)")
        status = {}
        for _ in range(20):
            payload = smoke.cli("pane-status", pane_id, "--json", check=False)
            status = payload.get("result", {})
            if status.get("running") is True:
                break
            time.sleep(0.5)
        smoke.require(status.get("running") is True, "the pane must be running", status)

        # ── pane-status: every pane in one answer ─────────────────────
        # The no-pane form is the API's aggregate: the CLI sends one empty
        # `paneStatus` request and the GUI answers every tile, non-terminals
        # with `status: null`. Assert the pane just created carries its status
        # document in that document (the old `--json` branch answered the raw
        # pane list, with no `status` at all).
        smoke.enter("pane-status (every pane)")
        all_status = smoke.result(smoke.cli("pane-status", "--json"), "pane-status (all)")
        entries = all_status.get("panes") or []
        mine = next((e for e in entries if e.get("pane_id") == pane_id), None)
        smoke.require(mine is not None, "the aggregate must list the pane", entries[:3])
        smoke.require(
            isinstance(mine.get("status"), dict) and "running" in mine["status"],
            "a terminal's aggregate row must carry its status document",
            mine,
        )

        # ── CLI process teardown, at volume ───────────────────────────
        # The Windows smoke once saw a CLI process exit with
        # STATUS_HEAP_CORRUPTION (0xC0000374) on an `inject`: no stdout, no
        # stderr, and it passed on rerun. Each CLI command is a throwaway
        # process that makes two connections (the best-effort `version`
        # probe, then the command itself), so a loop is how that class is
        # reproduced: N processes ≈ 2N connection teardowns. The crash is
        # the signal — never wrap this in a retry. `pane-status` is used
        # rather than `inject` because it makes the same two connections
        # without writing into the pane the later steps depend on.
        smoke.enter("CLI teardown stress")
        for _ in range(100):
            smoke.cli("pane-status", pane_id, "--json")

        # ── shell readiness: a line typed before the child attaches is read ──
        # by nothing (the repo's documented cold-shell hazard — measured past
        # 10 s on a cold runner). Quiescing is necessary but not sufficient:
        # the banner can finish while a quiet rc phase (no output) is still
        # running, so the shell must *answer* a probe before real input is
        # trusted. `idle_ms` is 0 until the first output and stays ~0 while
        # the shell keeps printing, so a quarter second of silence is the
        # fast path; the probe loop below is the proof.
        smoke.enter("shell readiness")
        idle_ms = 0
        for _ in range(120):
            payload = smoke.cli("pane-status", pane_id, "--json", check=False)
            idle_ms = int(payload.get("result", {}).get("idle_ms") or 0)
            if idle_ms >= 250:
                break
            time.sleep(0.25)
        smoke.require(
            idle_ms >= 250,
            "the shell must quiesce before input is injected",
            idle_ms,
        )
        # The probe retries until the shell answers: a probe typed before the
        # shell attaches is discarded (the same hazard as any injected line),
        # so a cold runner may need several rounds before one is read.
        # The marker is BUILT at shell runtime (`printf %s` / `for /l %i`), so
        # the typed command text never contains it — only the output line can
        # match, on every platform and line discipline, with no anchors. The
        # marker ends in a DIGIT: the cmd loop can only append its loop
        # variable, so the POSIX and cmd forms must build the same final
        # character (a letter ending made `...9X7%i` print `...9X77`).
        probe_cmd = (
            r"for /l %i in (7,1,7) do @echo SMOKE_READY_4Q%i"
            if WINDOWS
            else "printf 'SMOKE_READY_4Q%s\\n' 7"
        )
        answered = False
        for _ in range(10):
            smoke.cli("inject", pane_id, "--text", probe_cmd, "--json")
            if (
                smoke.wait_for_output(pane_id, "SMOKE_READY_4Q7", timeout_ms=3000).get(
                    "matched"
                )
                is True
            ):
                answered = True
                break
            time.sleep(1.0)
        if not answered:
            smoke.fail(
                "the shell must answer the readiness probe",
                smoke.diag(pane_id, "SMOKE_READY_4Q7"),
            )

        # ── a pane cannot read the GUI's (or CLI client's) environment ──
        smoke.process_hardening(pane_id)

        # ── inject -> pane-wait -> pane-read ──────────────────────────
        smoke.enter("inject + pane-wait")
        # The marker is built at shell runtime (see the probe): the typed
        # command's echo cannot contain it, so the wait matches only the
        # output line — the echo-spoof and wrap-splitting hazards are
        # designed out, not regexed around.
        first_cmd = (
            r"for /l %i in (2,1,2) do @echo SMOKE_7X9Q%i"
            if WINDOWS
            else "printf 'SMOKE_7X9Q%s\\n' 2"
        )
        smoke.cli("inject", pane_id, "--text", first_cmd, "--json")
        first_wait = smoke.wait_for_output(pane_id, "SMOKE_7X9Q2")
        if first_wait.get("matched") is not True:
            smoke.fail(
                "pane-wait must match the injected marker",
                {"wait": first_wait, **smoke.diag(pane_id, "SMOKE_7X9Q2")},
            )
        smoke.require(
            first_wait.get("matched") is True,
            "pane-wait must match the injected marker",
        )

        smoke.enter("pane-read")
        smoke.require(
            "SMOKE_7X9Q2" in smoke.read_pane(pane_id),
            "pane-read must contain the injected marker",
        )

        # ── scrollback: content that scrolled off the screen ──────────
        smoke.enter("pane-read (scrollback)")
        # Exactly 120 lines between the markers, on both platforms. The Windows
        # side used to list System32 — thousands of lines on a runner — which
        # pushed the oldest marker far outside the 200-line read, so the
        # assertion failed on content the test never meant to generate: what is
        # under test is that lines scrolled off the screen come back, not how
        # much output a directory happens to have. cmd needs the loop
        # parenthesised, or the trailing `& echo` joins the loop body.
        # Both markers are BUILT at shell runtime (see the probe), so the
        # typed line's echo never contains them: the wait can only match the
        # real output lines, and the wrap of the long echoed command cannot
        # split a marker that is not in it.
        fill = (
            r"for /l %i in (2,1,2) do @echo SMOKE_OLDEST_A1B%i&(for /l %i in (1,1,120) do @echo scroll_%i)&for /l %i in (4,1,4) do @echo SMOKE_NEWEST_C3D%i"
            if WINDOWS
            else "printf 'SMOKE_OLDEST_A1B%s\\n' 2; seq 1 120; printf 'SMOKE_NEWEST_C3D%s\\n' 4"
        )
        smoke.cli("inject", pane_id, "--text", fill, "--json")
        fill_wait = smoke.wait_for_output(pane_id, "SMOKE_NEWEST_C3D4")
        if fill_wait.get("matched") is not True:
            smoke.fail(
                "the scrollback fill must reach the pane",
                {"wait": fill_wait, **smoke.diag(pane_id, "SMOKE_NEWEST_C3D4")},
            )
        scrollback = smoke.read_pane(pane_id, lines=200)
        if "SMOKE_OLDEST_A1B2" not in scrollback:
            # Report the shape of what came back: a missing oldest marker means
            # either the read window missed it (too many lines between the
            # markers) or the grid kept no scrollback at all, and the first two
            # and last two lines tell those apart from the log alone.
            returned = scrollback.splitlines()
            smoke.fail(
                "pane-read must return scrollback, not just the visible screen",
                {
                    "lines_returned": len(returned),
                    "first": returned[:2],
                    "last": returned[-2:],
                    **smoke.diag(pane_id, "SMOKE_NEWEST_C3D4"),
                },
            )
        smoke.require("SMOKE_NEWEST_C3D4" in scrollback, "pane-read must return the newest line")

        # ── an unterminated OSC must not wedge the grid ───────────────
        # `ESC ]` opens a string and vte keeps its payload in an unbounded Vec:
        # before the guard, a program that opened one and kept writing grew the
        # GUI without a ceiling *and* stopped the pane rendering, because no
        # later byte was parsed as output. The guard closes the string at
        # 64 KiB, so the flood renders and the marker after it arrives - the
        # read here is `pane-read`, which serves grid rows, not committed lines
        # (the line parser was already capped, which is how the two paths
        # diverged in the first place).
        #
        # ONE program emits the introducer, the flood and the marker. Split
        # across injected commands the step proves nothing: the prompt between
        # them prints its own ESC sequences, which end the string before the
        # flood starts - measured by running this step with the guard's budget
        # removed, which passed until the three writes shared one process.
        smoke.enter("unterminated OSC")
        if WINDOWS:
            # ConPTY owns this test on Windows. The attached terminal (gpty) is
            # fed by conhost's re-emission of the child's VT, not by the child's
            # bytes, and an unterminated OSC is exactly what conhost buffers: the
            # introducer, the 92 KiB flood and the marker behind it never reach
            # the pane's grid. Measured twice - a typed `powershell` line (run
            # 41050887648) and a `pane-run` launch (the run after it) both left
            # the pane silent for the whole budget, with no error, while cmd
            # built-ins in the same session ran normally. So there is no
            # 64 KiB string for gpty's guard to close on this platform, and the
            # step skips rather than pretending.
            #
            # What it can prove here, and what nothing else in the smoke does:
            # that a real program launched through the shell runs and its output
            # reaches the grid. That is the control which separates "the guard"
            # from "the launch" on this platform.
            probe = "powershell -NoProfile -Command echo SMOKE_PW_8D1"
            started = smoke.result(
                smoke.cli("pane-run", "--command", probe, "--json"), "pane-run"
            )
            probe_pane = str(started.get("pane_id", ""))
            smoke.require(probe_pane != "", "the program probe pane must be created", started)
            probe_tail = ""
            for _ in range(120):
                probe_tail = smoke.read_pane(probe_pane, lines=40)
                if "SMOKE_PW_8D1" in probe_tail:
                    break
                time.sleep(0.5)
            if "SMOKE_PW_8D1" not in probe_tail:
                smoke.fail(
                    "a program launched through the pane-run shell must run and print",
                    {"command": probe, "pane_tail": probe_tail[-600:], **smoke.diag(probe_pane)},
                )
            print(
                "  skipped the OSC flood on Windows: ConPTY buffers an unterminated"
                " OSC before gpty's grid sees it",
                flush=True,
            )
        else:
            # 128 KiB, twice the budget, as whole lines so the flood is
            # realistic output rather than one unbroken run. The newline before
            # the marker keeps it off a wrap boundary: rows are joined with
            # `\n` by pane-read, which would split a marker that wrapped. The
            # marker is built by `printf` at runtime so the echoed command line
            # cannot contain it - the shell echoes what was typed, and a literal
            # marker there would satisfy the assertion with the grid empty.
            osc_command = (
                r"printf '\033]0;'; yes oscflood_0123456789 | head -c 131072; "
                r"printf '\nSMOKE_OSC_%s\n' GUARD_8D1"
            )
            smoke.cli("inject", pane_id, "--text", osc_command, "--json")

            # Stage 1: prove the flooding program ran. A step that cannot start
            # its own program must not report the guard as broken - that is the
            # mistake this split exists to prevent. The evidence is the flood's
            # own shape, not a marker line: the program emits thousands of
            # lines, so a marker printed before them has scrolled out of any
            # read window by the time the first poll lands (measured here - a
            # 131 KiB flood finished before the first `pane-read`). Rows that
            # *begin* with the token are the flood; a command line carries it
            # mid-line.
            def flood_rows(text: str) -> int:
                return sum(
                    1 for row in text.splitlines() if row.startswith("oscflood_0123456789")
                )

            began = ""
            for _ in range(120):
                began = smoke.read_pane(pane_id, lines=40)
                if flood_rows(began) >= 10:
                    break
                time.sleep(0.5)
            if flood_rows(began) < 10:
                smoke.fail(
                    "the injected OSC program must start (the pane shows no flood output)",
                    {"command": osc_command, "pane_tail": began[-600:], **smoke.diag(pane_id)},
                )

            # Stage 2: the marker the guard must let through. The loop exits on
            # the first hit, so the budget only costs time when the step is
            # already failing.
            osc_tail = ""
            for _ in range(120):
                osc_tail = smoke.read_pane(pane_id, lines=40)
                if "SMOKE_OSC_GUARD_8D1" in osc_tail:
                    break
                time.sleep(0.5)
            if "SMOKE_OSC_GUARD_8D1" not in osc_tail:
                smoke.fail(
                    "the grid must render output after an unterminated OSC",
                    {"pane_tail": osc_tail[-600:], **smoke.diag(pane_id)},
                )
            smoke.require(
                "SMOKE_OSC_GUARD_8D1" in osc_tail,
                "the grid must render output after an unterminated OSC",
            )

        # ── the shipped extension's transport ─────────────────────────
        # Runs the extension's own code inside the pane, where the per-PTY
        # GPTY_EVENT_* variables live, and asserts the pane reports Tier 1
        # `working` — the whole chain in one observable: pane environment ->
        # extension transport (socket or named pipe) -> capability check ->
        # translation -> GDScript drain -> agent state.
        smoke.enter("extension transport")
        sender = ROOT / "extensions" / "gpty-omp-events" / "tools" / "send-event.mjs"
        if shutil.which("node") is None:
            print("  node not on PATH — skipping; the extension cannot run here", flush=True)
        else:
            smoke.cli("inject", pane_id, "--text", f'node "{sender.as_posix()}"', "--json")
            state = {}
            # Both fields: Tier 3 (output is flowing, the node process is
            # printing) can also report `working`, and only Tier 1 proves the
            # capability-authenticated channel carried the event.
            #
            # The budget is sized for a process launch, not for the round trip
            # this step is about: it starts a cold `node` on the runner, and on
            # `windows-smoke` that outran the 10 s this used to allow — the pane
            # tail showed the echoed `node "…/send-event.mjs"` line and nothing
            # else, `idle_ms` 9837, so the step reported "the event never
            # arrived" for a Node.js that was still starting. The same mistake
            # was fixed in `test_bracketed_paste.gd` when a cold
            # `powershell.exe` outran its 10 s.
            for _ in range(120):
                state = smoke.cli("pane-status", pane_id, "--json", check=False).get("result", {})
                if state.get("agent_state") == "working" and state.get("agent_state_tier") == 1:
                    break
                time.sleep(0.5)
            if state.get("agent_state") != "working":
                smoke.fail(
                    "the extension's event must reach the pane as Tier 1 working",
                    {"status": state, "pane_tail": smoke.read_pane(pane_id, lines=20)[-600:]},
                )
            smoke.require(
                state.get("agent_state_tier") == 1,
                "the state must come from the capability-authenticated channel",
                state,
            )

        # ── gpty state: a program declaring its own pane state ────────
        # The CLI reads the credentials its parent pane injected
        # (GPTY_EVENT_SOCKET / GPTY_TERMINAL_SESSION_ID /
        # GPTY_EVENT_CAPABILITY) and submits a declaration on the event
        # socket. This is the Windows declaration path — ConPTY consumes the
        # `gpty_state` OSC before gpty's parser can see it — and the value is
        # deliberately not `working`, which the Tier 3 heuristic can report on
        # its own while output flows.
        smoke.enter("gpty state")
        # `inject` is the CLI's own process; a non-zero exit here is the
        # caller's crash, not the declaration command's. Keep the pane tail
        # anyway: the injected line may already have reached the shell, and a
        # child that crashed is evidence the caller's exit code is not the
        # whole story.
        code, _, inject_detail = smoke.cli_run(
            "inject",
            pane_id,
            "--text",
            f'"{smoke.cli_bin}" state needs-attention',
            "--json",
        )
        if code != 0:
            smoke.fail(
                "injecting the gpty state declaration failed",
                {
                    "exit": code,
                    "detail": inject_detail[:300],
                    "pane_tail": smoke.read_pane(pane_id, lines=20)[-600:],
                },
            )
        state = {}
        for _ in range(20):
            state = smoke.cli("pane-status", pane_id, "--json", check=False).get("result", {})
            if state.get("agent_state") == "needs-attention" and state.get("agent_state_tier") == 1:
                break
            time.sleep(0.5)
        if state.get("agent_state") != "needs-attention":
            smoke.fail(
                "`gpty state needs-attention` must declare the pane's state",
                {"status": state, "pane_tail": smoke.read_pane(pane_id, lines=20)[-600:]},
            )
        smoke.require(
            state.get("agent_state_tier") == 1,
            "a declaration must arrive over the capability-authenticated channel",
            state,
        )

        # ── broadcast to a tagged pane ────────────────────────────────
        smoke.enter("broadcast")
        broadcast = smoke.result(
            smoke.cli("broadcast", "--tags", "smoke", "--text", "echo BROADCAST_OK", "--json"),
            "broadcast",
        )
        smoke.require(broadcast.get("count") == 1, "broadcast must hit exactly the tagged pane", broadcast)
        smoke.require(
            smoke.wait_for_output(pane_id, "BROADCAST_OK").get("matched") is True,
            "broadcast text must reach the pane",
        )

        # ── pane-run: through the configured shell, exit code intact ──
        smoke.enter("pane-run")
        run = smoke.result(
            smoke.cli("pane-run", "--command", "echo SMOKE_COMPOUND && exit 7", "--json"),
            "pane-run",
        )
        run_id = run.get("pane_id")
        smoke.require(bool(run_id), "pane-run must return a pane_id", run)
        run_status = {}
        for _ in range(30):
            payload = smoke.cli("pane-status", run_id, "--json", check=False)
            run_status = payload.get("result", {})
            if run_status.get("running") is False:
                break
            time.sleep(0.5)
        if run_status.get("running") is not False:
            # Report the pane's own text as well as its status: "the command
            # never ran" and "it ran but the exit was never reported" look
            # identical in the status alone.
            smoke.fail(
                "the pane-run pane must exit",
                {
                    "status": run_status,
                    "pane_tail": smoke.read_pane(run_id, lines=20)[-400:],
                },
            )
        smoke.require(
            run_status.get("exit_code") == 7,
            "the compound command must exit 7",
            run_status,
        )
        smoke.require(
            "SMOKE_COMPOUND" in smoke.read_pane(run_id),
            "pane-run output must contain the compound marker",
        )
        smoke.cli("kill-pane", run_id, "--json")

        # ── a concept fires from real output ──────────────────────────
        # ConPTY renders line breaks as cursor moves (no LF), so the parser
        # only commits real command output after the row-advancing CSI fix;
        # before it, only CRLF-terminated input echoes matched. The seeded
        # concept's trigger demands the digit the shell appends at runtime, so
        # nothing typed can match it — the event below can only come from an
        # output line, and a parser regression fails this step instead of
        # shipping.
        smoke.enter("concept from output")
        concepts = smoke.result(
            smoke.cli("concept", "list", "--json"), "concept list"
        ).get("concepts", [])
        smoke.require(
            any(
                c.get("name") == smoke.CONCEPT_NAME and c.get("enabled") is True
                for c in concepts
            ),
            "the seeded concept must be loaded and enabled",
            [c.get("name") for c in concepts],
        )
        # Route it for real: with no receiver the capture is flushed back to
        # the terminal and toasted instead of consumed.
        viewer = smoke.result(
            smoke.cli("new-pane", "-t", "code_viewer", "--json"),
            "new-pane (code_viewer)",
        )
        viewer_id = viewer.get("pane_id")
        smoke.require(bool(viewer_id), "the code_viewer receiver must spawn", viewer)
        concept_cmd = (
            r"for /l %i in (1,1,1) do @echo SMOKE_CONCEPT_8K3%i"
            if WINDOWS
            else "printf 'SMOKE_CONCEPT_8K3%s\\n' 8"
        )
        smoke.cli("inject", pane_id, "--text", concept_cmd, "--json")
        matched = False
        for _ in range(40):
            events = smoke.result(
                smoke.event_rpc(
                    "eventsPoll", {"subscription_id": subscription, "limit": 64}
                ),
                "eventsPoll",
            ).get("events", [])
            if any(
                e.get("type") == "concept"
                and e.get("name") == smoke.CONCEPT_NAME
                and e.get("target") == "code_viewer"
                for e in events
            ):
                matched = True
                break
            time.sleep(0.5)
        if not matched:
            smoke.fail(
                "a concept must fire from the child's output on this platform",
                {"pane_tail": smoke.read_pane(pane_id, lines=20)[-400:]},
            )
        smoke.cli("kill-pane", viewer_id, "--json")

        # ── a plugin's concept fires from real output ─────────────────
        # The seeded plugin record also ships a concept, and the store is the
        # GUI's read model: this proves the whole delivery path live — record →
        # `installed_plugin_concepts()` → ConceptManager's merge → the engine
        # push — because the event below can only come from a match, and the
        # trigger demands a digit the shell appends at runtime, so no echoed
        # input line can produce it.
        smoke.enter("plugin concept from output")
        concepts = smoke.result(
            smoke.cli("concept", "list", "--json"), "concept list"
        ).get("concepts", [])
        smoke.require(
            any(c.get("name") == smoke.PLUGIN_CONCEPT for c in concepts),
            "the installed plugin's concept must be in the merged set",
            [c.get("name") for c in concepts],
        )
        plugin_cmd = (
            r"for /l %i in (1,1,1) do @echo SMOKE_PLUGIN_7Q2%i"
            if WINDOWS
            else "printf 'SMOKE_PLUGIN_7Q2%s\\n' 7"
        )
        smoke.cli("inject", pane_id, "--text", plugin_cmd, "--json")
        plugin_matched = False
        for _ in range(40):
            events = smoke.result(
                smoke.event_rpc(
                    "eventsPoll", {"subscription_id": subscription, "limit": 64}
                ),
                "eventsPoll",
            ).get("events", [])
            if any(
                e.get("type") == "concept" and e.get("name") == smoke.PLUGIN_CONCEPT
                for e in events
            ):
                plugin_matched = True
                break
            time.sleep(0.5)
        if not plugin_matched:
            smoke.fail(
                "a plugin's concept must fire from the child's output",
                {"pane_tail": smoke.read_pane(pane_id, lines=20)[-400:]},
            )

        # ── cli_view: a command's stdout streamed into a pane body ────
        # The pane runs argv directly (no shell, no PTY), so this step also
        # pins the two API halves that make it usable: `new-pane` carrying
        # `--arg` argv for the cli_view type, and `pane-read` serving the body
        # text of a pane that is not a terminal. The marker is read *after*
        # the child has printed and exited, which is what pins the view as a
        # retained ring rather than a live-only stream.
        smoke.enter("cli_view")
        if WINDOWS:
            view_program = os.environ.get("COMSPEC", "cmd.exe")
            view_argv = ["/c", "echo SMOKE_CLI_VIEW_5F2"]
        else:
            view_program = "/bin/sh"
            view_argv = ["-c", "printf 'SMOKE_CLI_VIEW_5F2\\n'"]
        view_cmd = ["new-pane", "-t", "cli_view", "--command", view_program]
        for arg in view_argv:
            view_cmd += ["--arg", arg]
        view_cmd += ["--json"]
        view = smoke.result(smoke.cli(*view_cmd), "new-pane (cli_view)")
        view_id = view.get("pane_id")
        smoke.require(bool(view_id), "new-pane must return a cli_view pane_id", view)
        smoke.require(view.get("type") == "cli_view", "the pane must report the cli_view type", view)
        view_text = ""
        for _ in range(40):
            view_text = smoke.read_pane(view_id, lines=50)
            if "SMOKE_CLI_VIEW_5F2" in view_text:
                break
            time.sleep(0.5)
        smoke.require(
            "SMOKE_CLI_VIEW_5F2" in view_text,
            "cli_view must stream the child's stdout into the pane body",
            view_text[-500:],
        )
        smoke.cli("kill-pane", view_id, "--json")

        # ── wiki: a directory-backed pane type ────────────────────────
        # The vault view is GUI-side, so the API half this pins is the
        # registration: `new-pane -t wiki` carries the new wire spelling
        # through the Rust enum, the GUI registry and the body map.
        smoke.enter("wiki")
        wiki = smoke.result(smoke.cli("new-pane", "-t", "wiki", "--json"), "new-pane (wiki)")
        wiki_id = wiki.get("pane_id")
        smoke.require(bool(wiki_id), "new-pane must return a wiki pane_id", wiki)
        smoke.require(wiki.get("type") == "wiki", "the pane must report the wiki type", wiki)
        smoke.cli("kill-pane", wiki_id, "--json")

        # ── pane-view: the pane's view surface over the socket ────────
        # One verb for what a person clicks. The mode arm needs no vault and
        # pins params -> registry -> handler -> the pane read-back; the graph
        # arm on the same vault-less pane is the refusal half (it answers an
        # app-state error, not a crash). Display-only, so it stays headless.
        smoke.enter("pane-view")
        view = smoke.result(smoke.cli("new-pane", "-t", "wiki", "--json"), "new-pane (view)")
        view_id = view.get("pane_id")
        smoke.require(bool(view_id), "new-pane must return a wiki pane_id", view)
        viewed = smoke.result(
            smoke.cli("pane-view", view_id, "--mode", "preview", "--json"), "pane-view"
        )
        smoke.require(
            viewed.get("view_mode") == "preview",
            "pane-view must report the mode the pane now shows",
            viewed,
        )
        graphless = smoke.cli("pane-view", view_id, "--graph", "--json", check=False)
        smoke.require(
            isinstance(graphless.get("error"), dict),
            "a pane with no vault must refuse the link graph",
            graphless,
        )
        smoke.cli("kill-pane", view_id, "--json")

        # ── pane-settings / pane-set: a pane's own settings ───────────
        # The closed table is GDScript, so `pane-settings` is the discovery
        # door an agent uses instead of guessing key names; `pane-set` writes
        # through the same table and answers the pane read back. A reserved
        # key (`rows` is the tile's) must refuse the whole call, and
        # `new-pane --setting` carries the vocabulary into the spawn.
        smoke.enter("pane-settings")
        table = smoke.result(smoke.cli("pane-settings", "--json"), "pane-settings")
        types = table.get("types") or {}
        media_keys = types.get("media") or {}
        smoke.require(
            (media_keys.get("file_path") or {}).get("kind") == "text",
            "pane-settings must publish a media pane's keys",
            media_keys,
        )
        smoke.require(
            (types.get("terminal") or {}).get("shell_env", {}).get("ipc") is False,
            "the table must mark the user's own env as not settable over IPC",
            types.get("terminal"),
        )
        smoke.require(
            "preview" in (((types.get("wiki") or {}).get("view_mode") or {}).get("values") or []),
            "pane-settings must publish a closed set a caller can pick from",
            (types.get("wiki") or {}).get("view_mode"),
        )

        smoke.enter("pane-set")
        created = smoke.result(
            smoke.cli(
                "new-pane", "-t", "code_viewer",
                "--setting", "pane_name=SmokeCreated", "--json",
            ),
            "new-pane --setting",
        )
        created_id = created.get("pane_id")
        smoke.require(bool(created_id), "new-pane must return a pane_id", created)
        smoke.require(
            (created.get("settings") or {}).get("pane_name") == "SmokeCreated",
            "new-pane must answer the settings the pane holds",
            created,
        )
        applied = smoke.result(
            smoke.cli(
                "pane-set", created_id,
                "--setting", "pane_name=SmokeSettings",
                "--setting", "view_mode=source",
                "--json",
            ),
            "pane-set",
        )
        changed = applied.get("changed") or []
        smoke.require("pane_name" in changed, "pane-set must report the keys that moved", applied)
        smoke.require("view_mode" in changed, "a second setting must land in one call", applied)
        smoke.require(
            (applied.get("settings") or {}).get("pane_name") == "SmokeSettings",
            "the answer must read the pane back",
            applied,
        )
        reserved = smoke.cli("pane-set", created_id, "--setting", "rows=30", "--json", check=False)
        smoke.require(
            isinstance(reserved.get("error"), dict),
            "a key the table reserves must be refused",
            reserved,
        )
        smoke.require(
            "cannot be applied" in str(reserved["error"].get("message", "")),
            "the refusal must name what it cannot take",
            reserved,
        )
        closed = smoke.cli(
            "pane-set", created_id, "--setting", "view_mode=bogus", "--json", check=False
        )
        smoke.require(
            isinstance(closed.get("error"), dict),
            "a value outside a closed set must be refused, not applied as a no-op",
            closed,
        )
        smoke.require(
            "view_mode" in str(closed["error"].get("message", "")),
            "the refusal must name the key it cannot take",
            closed,
        )
        smoke.cli("kill-pane", created_id, "--json")

        # ── media: a file-backed pane type ───────────────────────────
        # Playback is GUI-side and its formats are a closed local table, so
        # the API half this pins is the registration: `new-pane -t media`
        # carries the new wire spelling through the Rust enum, the GUI
        # registry and the body map.
        smoke.enter("media")
        media = smoke.result(smoke.cli("new-pane", "-t", "media", "--json"), "new-pane (media)")
        media_id = media.get("pane_id")
        smoke.require(bool(media_id), "new-pane must return a media pane_id", media)
        smoke.require(media.get("type") == "media", "the pane must report the media type", media)
        smoke.cli("kill-pane", media_id, "--json")

        # ── vault access: search and read over the pane API ──────────
        # The knowledge base is queried from outside a pane. Both methods are
        # answered natively by the control socket (no workspace state, no
        # GDScript hop), and search re-indexes changed notes first so a note
        # edited outside gPTY is visible to the next query.
        smoke.enter("vault")
        vault = smoke.tmp / smoke.VAULT_PATH
        (vault / "Alpha.md").write_text(
            "# Alpha\n\nownership and lifetimes\n", encoding="utf-8"
        )
        (vault / "notes" / "Beta.md").write_text(
            "# Beta\n\nborrow checker rules\n", encoding="utf-8"
        )

        found = smoke.result(
            smoke.cli("vault", "search", str(vault), "ownership", "--json"),
            "vault search",
        )
        smoke.require(found.get("total") == 1, "vault search must find the term", found)
        hits = found.get("results") or []
        smoke.require(
            bool(hits) and hits[0].get("path") == "Alpha.md",
            "vault search must name the note path",
            found,
        )
        smoke.require(
            found.get("truncated") is False,
            "a small vault must not report a truncated walk",
            found,
        )

        (vault / "Alpha.md").write_text(
            "# Alpha\n\nownership, lifetimes, and pinning\n", encoding="utf-8"
        )
        fresh = smoke.result(
            smoke.cli("vault", "search", str(vault), "pinning", "--json"),
            "vault search (fresh)",
        )
        smoke.require(
            fresh.get("total") == 1,
            "vault search must re-index notes changed outside gPTY",
            fresh,
        )

        # A damaged index must recover, not end the verb: the store is a cache
        # of the vault, so the next search re-reads it. The damaged file is
        # moved aside under a fixed name and a fresh store answers.
        index = smoke.state_dir() / "vaults.db"
        damage = b"\x0d\x00\x00\x00 this is not a database" * 200
        index.write_bytes(damage)
        recovered = smoke.result(
            smoke.cli("vault", "search", str(vault), "pinning", "--json"),
            "vault search (after index damage)",
        )
        smoke.require(
            recovered.get("total") == 1,
            "a damaged vault index must be replaced and rebuilt from the vault",
            recovered,
        )
        quarantine = smoke.state_dir() / "vaults.db.corrupt"
        smoke.require(
            quarantine.exists() and quarantine.read_bytes() == damage,
            "the damaged index must be moved aside, never deleted",
            str(quarantine),
        )

        note = smoke.result(
            smoke.cli("vault", "read", str(vault), "notes/Beta.md", "--json"),
            "vault read",
        )
        smoke.require(
            "borrow checker rules" in (note.get("text") or ""),
            "vault read must return the note text",
            note,
        )
        smoke.require(
            note.get("truncated") is False and note.get("path") == "notes/Beta.md",
            "vault read must answer the note document",
            note,
        )

        # The authored layer's one agent verb is a routed (GDScript) method
        # because its store is Godot's user:// — this is the live proof that
        # the registration, the GUI dispatch and the store write all agree.
        # Set then clear, so the run leaves no declaration behind.
        declared = smoke.result(
            smoke.cli(
                "vault", "weight", str(vault), "notes/Beta.md", "Alpha.md",
                "--weight", "40", "--json",
            ),
            "vault weight",
        )
        smoke.require(
            declared.get("weight") == 40
            and declared.get("src") == "notes/Beta.md"
            and declared.get("target") == "Alpha.md",
            "vault weight must answer the declared pair",
            declared,
        )
        cleared = smoke.result(
            smoke.cli(
                "vault", "weight", str(vault), "notes/Beta.md", "Alpha.md",
                "--clear", "--json",
            ),
            "vault weight (clear)",
        )
        smoke.require(cleared.get("weight") == 0, "clearing must answer weight 0", cleared)

        # `--json` prints the response envelope *and* exits nonzero for an RPC
        # error: the envelope carries the stable `code` the wiki pane also
        # switches on, and the status is the success signal a script branches
        # on.
        code, missing, _ = smoke.cli_run(
            "vault", "read", str(vault), "missing.md", "--json"
        )
        smoke.require(
            code != 0,
            "--json must exit nonzero when the command fails",
            code,
        )
        error = missing.get("error") or {}
        smoke.require(
            (error.get("data") or {}).get("code") == "not_found",
            "reading a missing note must answer not_found",
            missing,
        )

        # ── kill-pane ─────────────────────────────────────────────────
        smoke.enter("kill-pane")
        before = smoke.pane_count()
        smoke.cli("kill-pane", pane_id, "--json")
        after = smoke.pane_count()
        smoke.require(after == before - 1, f"kill-pane must decrement the pane count ({before} -> {after})")
        killed = smoke.result(
            smoke.event_rpc("eventsPoll", {"subscription_id": subscription, "limit": 64}),
            "eventsPoll",
        ).get("events", [])
        smoke.require(
            any(e.get("type") == "pane" and e.get("event") == "killed" for e in killed),
            "eventsPoll must deliver the pane killed event",
            killed[:3],
        )

        # ── pane-view --graph: the deferred answer, on a real vault ────
        # The graph is queried, modelled and laid out on a worker thread, so the
        # GUI answers the socket request when the canvas lands instead of from
        # inside the drain loop. The Knowledge Base profile is a real vault
        # (`@knowledge`), which is what the graph needs to have anything to
        # draw. Loading it replaces the active workspace, so this runs after
        # every step that holds a pane id from the earlier ones (`kill-pane`
        # above kills the `new-pane` section's pane by that id).
        smoke.enter("pane-view graph")
        smoke.result(
            smoke.cli("profile", "load", smoke.KNOWLEDGE_PROFILE, "--json"),
            "profile load (knowledge base)",
        )
        kb_panes = smoke.result(
            smoke.cli("list-panes", "--json"), "list-panes (knowledge)"
        ).get("panes", [])
        kb_wiki = next((p for p in kb_panes if p.get("type") == "wiki"), None)
        smoke.require(
            kb_wiki is not None,
            "the Knowledge Base profile must open a wiki pane",
            kb_panes,
        )
        kb_graphed = smoke.result(
            smoke.cli("pane-view", kb_wiki["id"], "--graph", "--json"), "pane-view --graph"
        )
        smoke.require(
            kb_graphed.get("graph") is True,
            "pane-view --graph must answer with the canvas it opened",
            kb_graphed,
        )

        # ── profiles provided by an installed plugin ──────────────────
        # The profiles migration moved the five tool layouts out of the app and
        # onto plugin repos, and the GUI lists what `gpty plugin install`
        # recorded in the store (it never parses a manifest). Running this last
        # also proves `profileLoad` works on a plugin-sourced profile: the tile
        # below is a plain terminal, so activation starts a pane rather than
        # asking for trust in a dialog nobody can answer here.
        smoke.enter("plugin-provided profile")
        names = smoke.result(smoke.cli("profile", "list", "--json"), "profile list").get(
            "profiles", []
        )
        smoke.require(
            smoke.PLUGIN_PROFILE in names,
            "the installed plugin's profile must be listed",
            names,
        )
        smoke.result(
            smoke.cli("profile", "load", smoke.PLUGIN_PROFILE, "--json"), "profile load"
        )
        panes = smoke.result(smoke.cli("list-panes", "--json"), "list-panes").get(
            "panes", []
        )
        smoke.require(
            any(p.get("id") == smoke.PLUGIN_TILE_ID for p in panes),
            "the plugin profile's tile must be the pane that exists",
            panes,
        )

        # ── plugin admin notice ───────────────────────────────────────
        # The other half of the store's read path: `gpty plugin uninstall`
        # rewrites it while the GUI is running, and the notification the CLI
        # fires afterwards is what makes the row leave the list without a
        # restart (before that, a running GUI read the store only at launch
        # and after an install review, so `disable` looked like it did
        # nothing). The answer to the notification is sent after the refresh,
        # so the next `profile list` must already be missing the profile.
        smoke.enter("plugin admin notice")
        # `plugin` prints its payload directly (no RPC envelope) — unlike the
        # pane-API commands, which answer with one.
        removed = smoke.cli("plugin", "uninstall", smoke.PLUGIN_ID, "--json")
        smoke.require(
            removed.get("removed") is True,
            "uninstall must report the record removed",
            removed,
        )
        names = smoke.result(smoke.cli("profile", "list", "--json"), "profile list").get(
            "profiles", []
        )
        smoke.require(
            smoke.PLUGIN_PROFILE not in names,
            "a running GUI must drop an uninstalled plugin's profile",
            names,
        )
        concepts = smoke.result(
            smoke.cli("concept", "list", "--json"), "concept list"
        ).get("concepts", [])
        smoke.require(
            not any(c.get("name") == smoke.PLUGIN_CONCEPT for c in concepts),
            "a running GUI must drop an uninstalled plugin's concept",
            [c.get("name") for c in concepts],
        )

        # ── restart handoff: the relaunched window waits for the socket ──
        # Last, and nothing may need the primary afterwards: the case stops
        # it so the restart window can take over.
        smoke.restart_hands_the_socket_over()

        smoke.enter("teardown")
        print("PASS")
        return 0
    except SmokeFailure as failure:
        print(f"FAIL [{smoke.step}]: {failure}", file=sys.stderr)
        print("--- Godot log (tail) ---", file=sys.stderr)
        print(smoke.log_tail(), file=sys.stderr)
        return 1
    finally:
        smoke.teardown()
        shutil.rmtree(smoke.tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
