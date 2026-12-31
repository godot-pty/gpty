#!/usr/bin/env python3
"""Build and query per-round factory statistics.

Events are append-only JSON lines in TEMP/factory/<round>/events.jsonl.  The
tool rebuilds stats.json from those events, the round artifacts and the OMP
session JSONL usage records.  It records metadata, counts, usage, costs and
timings only: never prompts, source text, finding content or environment values.
"""
from __future__ import annotations

import argparse
import json
import hashlib
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path

TOKEN_KEYS = ("input", "output", "cacheRead", "cacheWrite", "reasoningTokens", "totalTokens")
COST_KEYS = ("input", "output", "cacheRead", "cacheWrite", "total")


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def parse_at(value):
    if not value:
        return None
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


def duration(start, end):
    a, b = parse_at(start), parse_at(end)
    if a is None or b is None:
        return None
    return max(0.0, round((b - a).total_seconds(), 3))


def load_json(path: Path, default):
    try:
        return json.loads(path.read_text())
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return default


def add_num(a, b):
    return float(a) + float(b)


def atomic_write(path: Path, value):
    tmp = path.with_name(path.name + ".tmp." + str(os.getpid()))
    tmp.write_text(json.dumps(value, indent=2, sort_keys=False) + "\n")
    os.chmod(tmp, 0o600)
    tmp.replace(path)


def read_events(round_dir: Path):
    path = round_dir / "events.jsonl"
    events = []
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return events
    for line in lines:
        if not line.strip():
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(event, dict) and isinstance(event.get("type"), str):
            events.append(event)
    return events


def append_event(round_dir: Path, event_type: str, data: dict):
    round_dir.mkdir(parents=True, exist_ok=True)
    event = {"at": utc_now(), "type": event_type, "data": data or {}}
    path = round_dir / "events.jsonl"
    with path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(event, separators=(",", ":")) + "\n")
        fh.flush()
        os.fsync(fh.fileno())
    os.chmod(path, 0o600)
    return event


def empty_tokens():
    return {key: 0 for key in TOKEN_KEYS}


def empty_cost():
    return {key: 0.0 for key in COST_KEYS}


def collect_omp_session(session_dir: Path):
    result = {
        "session_dir": str(session_dir),
        "session_ids": [],
        "models": [],
        "tokens": empty_tokens(),
        "cost": empty_cost(),
        "requests": {"total": 0, "successful": 0, "failed": 0},
        "first_request_at": None,
        "last_request_at": None,
        "request_timestamps": [],
    }
    if not session_dir.exists():
        return result
    for path in sorted(session_dir.rglob("*.jsonl")):
        try:
            lines = path.read_text(errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(record, dict):
                continue
            if record.get("type") == "session":
                sid = record.get("id")
                if isinstance(sid, str) and sid not in result["session_ids"]:
                    result["session_ids"].append(sid)
            if record.get("type") == "model_change":
                model = record.get("model")
                if isinstance(model, str) and model not in result["models"]:
                    result["models"].append(model)
            message = record.get("message")
            if not isinstance(message, dict):
                continue
            usage = message.get("usage") or record.get("usage")
            if not isinstance(usage, dict):
                continue
            result["requests"]["total"] += 1
            result["requests"]["successful"] += 1
            timestamp = record.get("timestamp") or message.get("timestamp")
            if isinstance(timestamp, str):
                result["request_timestamps"].append(timestamp)
            for key in TOKEN_KEYS:
                value = usage.get(key)
                if isinstance(value, (int, float)):
                    result["tokens"][key] += value
            cost = usage.get("cost")
            if isinstance(cost, dict):
                for key in COST_KEYS:
                    value = cost.get(key)
                    if isinstance(value, (int, float)):
                        result["cost"][key] += value
    timestamps = sorted(t for t in result["request_timestamps"] if parse_at(t))
    if timestamps:
        result["first_request_at"] = timestamps[0]
        result["last_request_at"] = timestamps[-1]
    if result["tokens"]["totalTokens"]:
        # The cost values are provider-reported; preserve precision for JSON.
        for key in COST_KEYS:
            result["cost"][key] = round(result["cost"][key], 12)
    return result


def git_output(repo: Path, args):
    try:
        proc = subprocess.run(
            ["git", *args], cwd=repo, text=True, capture_output=True, timeout=20
        )
        if proc.returncode != 0:
            return ""
        return proc.stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def git_commits(repo: Path, start_sha: str, end_sha: str):
    if not start_sha or not end_sha or start_sha == end_sha:
        return []
    out = git_output(repo, [
        "log", "--reverse", "--format=%H%x1f%s%x1f%P%x1f%G?%x1f%cI%x1f%B%x1e",
        f"{start_sha}..{end_sha}",
    ])
    commits = []
    for record in out.split("\x1e"):
        record = record.strip("\n")
        if not record:
            continue
        parts = record.split("\x1f")
        if len(parts) < 6:
            continue
        sha, subject, parents, signature, committed_at, body = parts[:6]
        changed = []
        numstat = git_output(repo, ["diff-tree", "--no-commit-id", "--numstat", "-r", sha])
        for line in numstat.splitlines():
            bits = line.split("\t")
            if len(bits) != 3:
                continue
            ins, dels, path = bits
            changed.append({
                "path": path,
                "insertions": int(ins) if ins.isdigit() else None,
                "deletions": int(dels) if dels.isdigit() else None,
            })
        rows = sorted(set(re.findall(r"^Roadmap:\s*([A-Z]+-[0-9]+)\s*$", body, re.M)))
        commits.append({
            "sha": sha,
            "subject": subject,
            "parents": parents.split() if parents else [],
            "signature": signature,
            "committed_at": committed_at,
            "files": changed,
            "roadmap": rows,
        })
    return commits


def findings_summary(round_dir: Path, scan: int):
    data = load_json(round_dir / f"ocr-findings-{scan}.json", [])
    if not isinstance(data, list):
        data = []
    by_source = Counter()
    by_severity = Counter()
    by_path = Counter()
    by_group = Counter()
    for item in data:
        if not isinstance(item, dict):
            continue
        source = item.get("source") if isinstance(item.get("source"), str) else "unknown"
        finding = item.get("finding") if isinstance(item.get("finding"), dict) else {}
        by_source[source] += 1
        by_severity[str(finding.get("severity", "unknown"))] += 1
        if isinstance(finding.get("path"), str):
            by_path[finding["path"]] += 1
        if isinstance(finding.get("group"), str):
            by_group[finding["group"]] += 1
    return {
        "count": len(data),
        "by_source": dict(by_source),
        "by_severity": dict(by_severity),
        "by_path": dict(by_path),
        "by_group": dict(by_group),
    }


def dispositions_for_scan(round_dir: Path, scan: int):
    path = round_dir / f"ocr-triage-{scan}.json"
    if not path.exists():
        path = round_dir / "ocr-triage.json"
    data = load_json(path, {})
    if not isinstance(data, dict) or data.get("scan") != scan:
        return []
    findings = load_json(round_dir / f"ocr-findings-{scan}.json", [])
    if not isinstance(findings, list):
        findings = []
    out = []
    for item in data.get("dispositions", []):
        if not isinstance(item, dict):
            continue
        idx = item.get("index")
        finding = {}
        if isinstance(idx, int) and 0 <= idx < len(findings):
            wrapped = findings[idx]
            if isinstance(wrapped, dict):
                finding = wrapped.get("finding") if isinstance(wrapped.get("finding"), dict) else {}
                source = wrapped.get("source")
            else:
                source = None
        else:
            source = None
        evidence = item.get("evidence") if isinstance(item.get("evidence"), str) else ""
        out.append({
            "scan": scan,
            "index": idx,
            "fingerprint": item.get("fingerprint"),
            "status": item.get("status"),
            "commit": item.get("commit") or None,
            "source": source,
            "path": finding.get("path"),
            "severity": finding.get("severity"),
            "evidence_length": len(evidence),
        })
    return out


def failed_checks_from_logs(round_dir: Path, attempt):
    names = []
    for name in (f"push-{attempt}.stdout.log", f"push-{attempt}.stderr.log"):
        path = round_dir / name
        if not path.exists():
            continue
        try:
            text = path.read_text(errors="replace")
        except OSError:
            continue
        for line in text.splitlines():
            match = re.match(r"^\s*FAIL\s+(.+?)\s*$", line)
            if match:
                names.append(match.group(1)[:200])
    return names


def rebuild(round_dir: Path):
    state = load_json(round_dir / "state.json", {})
    events = read_events(round_dir)
    round_start = next((e for e in events if e.get("type") == "round_start"), None)
    start_data = round_start.get("data", {}) if round_start else {}
    repo = Path(git_output(Path.cwd(), ["rev-parse", "--show-toplevel"]).strip() or os.getcwd())

    limits = start_data.get("limits", state.get("limits", {}))
    ocr_config = start_data.get("ocr", state.get("ocr", {}))
    limits_history = [{
        "at": round_start.get("at") if round_start else None,
        "limits": limits,
        "initial": True,
    }]
    for event in events:
        if event.get("type") == "limits_update":
            limits_history.append({
                "at": event.get("at"),
                "limits": event.get("data", {}).get("limits", {}),
            })

    phase_records = []
    open_phases = defaultdict(list)
    phase_attempts = Counter()
    for event in events:
        etype = event.get("type")
        data = event.get("data") or {}
        if etype == "phase_start":
            phase = data.get("phase")
            if not isinstance(phase, str):
                continue
            phase_attempts[phase] += 1
            rec = {
                "phase": phase,
                "attempt": phase_attempts[phase],
                "started_at": event.get("at"),
                "ended_at": None,
                "duration_seconds": None,
                "status": "running",
                "exit_code": None,
                "reason": None,
                "session_dir": data.get("session_dir"),
                "provider": data.get("provider"),
                "model": data.get("model"),
                "effort": data.get("effort"),
                "resumed": bool(data.get("resume")),
                "rows": data.get("rows", []),
                "resolved": data.get("resolved", []),
                "blockers": data.get("blockers", []),
                "commits": [],
                "tokens": empty_tokens(),
                "cost": empty_cost(),
                "requests": {"total": 0, "successful": 0, "failed": 0},
                "request_timestamps": [],
                "first_request_at": None,
                "last_request_at": None,
                "session_ids": [],
                "models": [],
            }
            open_phases[phase].append(rec)
            phase_records.append(rec)
        elif etype == "phase_end":
            phase = data.get("phase")
            queue = open_phases.get(phase) if isinstance(phase, str) else None
            rec = queue.pop(0) if queue else {
                "phase": phase,
                "attempt": phase_attempts[phase] + 1,
                "started_at": None,
                "duration_seconds": None,
                "session_dir": data.get("session_dir"),
                "provider": data.get("provider"),
                "model": data.get("model"),
                "effort": data.get("effort"),
                "resumed": bool(data.get("resume")),
                "rows": [],
                "resolved": [],
                "blockers": [],
                "commits": [],
                "tokens": empty_tokens(),
                "cost": empty_cost(),
                "requests": {"total": 0, "successful": 0, "failed": 0},
            }
            if rec not in phase_records:
                phase_records.append(rec)
            if data.get("attempt") is not None:
                rec["attempt"] = data.get("attempt")
            rec["ended_at"] = event.get("at")
            rec["duration_seconds"] = duration(rec.get("started_at"), event.get("at"))
            rec["status"] = data.get("status", "completed")
            rec["exit_code"] = data.get("exit_code")
            rec["reason"] = data.get("reason")
            rec["session_dir"] = data.get("session_dir", rec.get("session_dir"))
            rec["provider"] = data.get("provider") or rec.get("provider")
            rec["model"] = data.get("model") or rec.get("model")
            rec["effort"] = data.get("effort", rec.get("effort"))
            rec["rows"] = data.get("rows", rec.get("rows", []))
            rec["resolved"] = data.get("resolved", rec.get("resolved", []))
            rec["blockers"] = data.get("blockers", rec.get("blockers", []))
            rec["commits"] = data.get("commits", rec.get("commits", []))
    for rec in phase_records:
        session_dir = rec.get("session_dir")
        if isinstance(session_dir, str) and session_dir:
            collected = collect_omp_session(Path(session_dir))
            rec.update({key: collected[key] for key in (
                "session_ids", "models", "tokens", "cost", "requests",
                "first_request_at", "last_request_at", "request_timestamps",
            )})
            if not rec.get("model") and collected["models"]:
                rec["model"] = collected["models"][0]
    for rec in phase_records:
        if rec.get("status") == "running":
            rec["status"] = "interrupted"

    ocr_attempts = {}
    for event in events:
        etype = event.get("type")
        data = event.get("data") or {}
        if etype == "ocr_scan_start":
            key = (data.get("scan"), data.get("attempt", 1))
            ocr_attempts[key] = {
                "scan": data.get("scan"),
                "attempt": data.get("attempt", 1),
                "provider": data.get("provider") or ocr_config.get("provider"),
                "model": data.get("model") or ocr_config.get("model"),
                "scope": data.get("scope", {}),
                "changed_paths": data.get("changed_paths", []),
                "changed_path_count": data.get("changed_path_count", len(data.get("changed_paths", []))),
                "gdscript_changed": bool(data.get("gdscript_changed")),
                "mirror_pass": bool(data.get("mirror_pass", data.get("gdscript_changed"))),
                "per_pass_reserved_tokens": data.get("per_pass_reserved_tokens"),
                "reserved_tokens": data.get("reserved_tokens"),
                "timeout": data.get("timeout"),
                "max_attempts": data.get("max_attempts"),
                "report": data.get("report"),
                "mirror": data.get("mirror"),
                "started_at": event.get("at"),
                "ended_at": None,
                "duration_seconds": None,
                "status": "running",
                "exit_code": None,
                "failure_reason": None,
                "findings": None,
                "actual_tokens": None,
                "actual_tokens_reason": "OCR report exposes no token usage",
            }
        elif etype == "ocr_scan_end":
            key = (data.get("scan"), data.get("attempt", 1))
            rec = ocr_attempts.get(key)
            if rec is None:
                rec = {"scan": data.get("scan"), "attempt": data.get("attempt", 1), "started_at": None}
                ocr_attempts[key] = rec
            rec["ended_at"] = event.get("at")
            rec["duration_seconds"] = duration(rec.get("started_at"), event.get("at"))
            rec["status"] = data.get("status", "completed")
            rec["exit_code"] = data.get("exit_code")
            rec["failure_reason"] = data.get("failure_reason")
            rec["reserved_tokens"] = data.get("reserved_tokens", rec.get("reserved_tokens"))
            rec["per_pass_reserved_tokens"] = data.get("per_pass_reserved_tokens", rec.get("per_pass_reserved_tokens"))
            if data.get("findings_count") is not None:
                rec["findings_count"] = data.get("findings_count")
    scans = []
    for rec in sorted(ocr_attempts.values(), key=lambda r: (r.get("scan") or 0, r.get("attempt") or 0)):
        if rec.get("status") == "completed" and isinstance(rec.get("scan"), int):
            rec["findings"] = findings_summary(round_dir, rec["scan"])
            rec["findings_count"] = rec["findings"]["count"]
        scans.append(rec)

    triage_records = []
    for event in events:
        if event.get("type") == "triage_record":
            data = event.get("data") or {}
            triage_records.append({
                "scan": data.get("scan"),
                "worker_ran": bool(data.get("worker_ran")),
                "confirmed": data.get("confirmed", 0),
                "unconfirmed": data.get("unconfirmed", 0),
                "carried": data.get("carried", 0),
                "new": data.get("new", 0),
                "duplicates": data.get("duplicates", 0),
                "finished_at": event.get("at"),
            })
    dispositions = []
    for scan in sorted({rec.get("scan") for rec in scans if isinstance(rec.get("scan"), int)}):
        dispositions.extend(dispositions_for_scan(round_dir, scan))
    fix_records = []
    for event in events:
        if event.get("type") == "fix_record":
            data = event.get("data") or {}
            fix_records.append({
                "scan": data.get("scan"),
                "index": data.get("index"),
                "commit": data.get("commit") or None,
                "resolved": data.get("resolved", []),
                "status": data.get("status"),
                "before": data.get("before"),
                "after": data.get("after"),
                "finished_at": event.get("at"),
            })

    push_attempts = []
    push_open = {}
    for event in events:
        etype = event.get("type")
        data = event.get("data") or {}
        if etype == "push_start":
            attempt = data.get("attempt", 1)
            push_open[attempt] = {
                "attempt": attempt,
                "started_at": event.get("at"),
                "ended_at": None,
                "duration_seconds": None,
                "status": "running",
                "exit_code": None,
                "head": data.get("head"),
                "origin_dev_before": data.get("origin_dev_before"),
                "origin_dev_after": None,
                "pushed_sha": None,
                "already_landed": False,
                "log_dir": data.get("log_dir"),
                "stdout": data.get("stdout"),
                "stderr": data.get("stderr"),
                "failed_checks": [],
                "control_plane_changed": False,
            }
        elif etype == "push_end":
            attempt = data.get("attempt", 1)
            rec = push_open.pop(attempt, None) or {"attempt": attempt, "started_at": None}
            rec["ended_at"] = event.get("at")
            rec["duration_seconds"] = duration(rec.get("started_at"), event.get("at"))
            rec["status"] = data.get("status", "completed")
            rec["exit_code"] = data.get("exit_code")
            rec["origin_dev_before"] = data.get("origin_dev_before", rec.get("origin_dev_before"))
            rec["origin_dev_after"] = data.get("origin_dev_after")
            rec["head"] = data.get("head", rec.get("head"))
            rec["pushed_sha"] = data.get("pushed_sha")
            rec["already_landed"] = bool(data.get("already_landed"))
            rec["log_dir"] = data.get("log_dir", rec.get("log_dir"))
            rec["stdout"] = data.get("stdout", rec.get("stdout"))
            rec["stderr"] = data.get("stderr", rec.get("stderr"))
            rec["control_plane_changed"] = bool(data.get("control_plane_changed"))
            rec["failed_checks"] = failed_checks_from_logs(round_dir, attempt)
            push_attempts.append(rec)
    for rec in push_open.values():
        rec["status"] = "interrupted"
        push_attempts.append(rec)
    push_attempts.sort(key=lambda r: r.get("attempt") or 0)

    end_event = None
    stop_event = None
    for event in events:
        if event.get("type") == "round_end":
            end_event = event
        elif event.get("type") == "stop":
            stop_event = event
    terminal = end_event or stop_event
    status = "running"
    stop_reason = None
    if end_event:
        status = end_event.get("data", {}).get("status", "completed")
        stop_reason = end_event.get("data", {}).get("stop_reason")
    elif stop_event:
        status = stop_event.get("data", {}).get("status", "failed")
        stop_reason = stop_event.get("data", {}).get("reason")
    elif state.get("phase") == "done":
        status = "completed"
    ended_at = terminal.get("at") if terminal else None
    start_at = round_start.get("at") if round_start else None
    head = git_output(repo, ["rev-parse", "HEAD"]).strip() or None
    commits = git_commits(repo, state.get("start_sha") or start_data.get("start_sha") or "", head or "")

    totals = {
        "omp_tokens": empty_tokens(),
        "omp_cost": empty_cost(),
        "ocr_reserved_tokens": 0,
        "ocr_actual_tokens": None,
        "ocr_actual_tokens_reason": "OCR reports expose no token usage",
        "scans": len({r.get("scan") for r in scans if r.get("status") == "completed"}),
        "ocr_attempts": len(scans),
        "triage_runs": sum(1 for r in triage_records if r.get("worker_ran")),
        "triage_runs_total": len(triage_records),
        "fixes": len([r for r in fix_records if r.get("commit")]),
        "fix_steps": len(fix_records),
        "confirmed_findings": sum(1 for d in dispositions if d.get("status") == "confirmed"),
        "unconfirmed_findings": sum(1 for d in dispositions if d.get("status") == "unconfirmed"),
        "gate_repairs": sum(1 for r in phase_records if str(r.get("phase", "")).startswith("gate-repair")),
        "push_attempts": len(push_attempts),
        "commits": len(commits),
        "rows_closed": len(state.get("rows", [])),
        "phase_duration_seconds": round(sum(r.get("duration_seconds") or 0 for r in phase_records), 3),
        "total_duration_seconds": duration(start_at, ended_at),
    }
    for rec in phase_records:
        for key in TOKEN_KEYS:
            totals["omp_tokens"][key] += rec["tokens"].get(key, 0)
        for key in COST_KEYS:
            totals["omp_cost"][key] += rec["cost"].get(key, 0.0)
    for key in COST_KEYS:
        totals["omp_cost"][key] = round(totals["omp_cost"][key], 12)
    totals["ocr_reserved_tokens"] = state.get("ocr_tokens_reserved", sum((r.get("reserved_tokens") or 0) for r in scans))
    totals["reported_state_cost"] = state.get("cost_spent", 0.0)
    totals["rows"] = state.get("rows", start_data.get("rows", []))

    stats = {
        "version": 1,
        "round_id": state.get("round_id") or start_data.get("round_id") or round_dir.name,
        "selector": state.get("selector", start_data.get("selector", {})),
        "requested_rows": start_data.get("rows", state.get("rows", [])),
        "resolved_rows": state.get("rows", start_data.get("rows", [])),
        "start_sha": state.get("start_sha") or start_data.get("start_sha"),
        "end_sha": head,
        "status": status,
        "stop_reason": stop_reason,
        "started_at": start_at,
        "ended_at": ended_at,
        "duration_seconds": duration(start_at, ended_at),
        "limits": limits,
        "limit_history": limits_history,
        "ocr_config": ocr_config,
        "phases": phase_records,
        "ocr": {
            "provider": ocr_config.get("provider"),
            "model": ocr_config.get("model"),
            "timeout": ocr_config.get("timeout"),
            "max_tokens": ocr_config.get("max_tokens"),
            "max_total_tokens": ocr_config.get("max_total_tokens"),
            "total_reserved_tokens": totals["ocr_reserved_tokens"],
            "actual_tokens": None,
            "actual_tokens_reason": "OCR reports expose no token usage",
            "attempts": scans,
            "triages": triage_records,
        },
        "dispositions": dispositions,
        "fixes": fix_records,
        "pushes": push_attempts,
        "commits": commits,
        "totals": totals,
        "privacy": {
            "contains_prompt_text": False,
            "contains_source_text": False,
            "contains_finding_content": False,
            "contains_environment_values": False,
        },
        "artifacts": {
            "events": str(round_dir / "events.jsonl"),
            "state": str(round_dir / "state.json"),
        },
    }
    atomic_write(round_dir / "stats.json", stats)
    return stats


def init_round(round_dir: Path, args):
    limits = json.loads(args.limits_json)
    ocr = json.loads(args.ocr_json)
    rows = json.loads(args.rows_json)
    events = round_dir / "events.jsonl"
    if events.exists():
        events.unlink()
    append_event(round_dir, "round_start", {
        "round_id": args.round_id,
        "start_sha": args.start_sha,
        "selector": {"kind": args.selector_kind, "value": args.selector_value},
        "rows": rows,
        "limits": limits,
        "ocr": ocr,
    })
    return rebuild(round_dir)


def bootstrap_round(round_dir: Path):
    events = round_dir / "events.jsonl"
    if events.exists():
        return rebuild(round_dir)
    state = load_json(round_dir / "state.json", {})
    append_event(round_dir, "round_start", {
        "round_id": state.get("round_id", round_dir.name),
        "start_sha": state.get("start_sha"),
        "selector": state.get("selector", {}),
        "rows": state.get("rows", []),
        "limits": state.get("limits", {}),
        "ocr": state.get("ocr", {}),
        "backfilled": True,
    })
    return rebuild(round_dir)


def load_stats(round_dir: Path):
    path = round_dir / "stats.json"
    if path.exists():
        stats = load_json(path, None)
        if isinstance(stats, dict):
            return stats
    if (round_dir / "events.jsonl").exists():
        return rebuild(round_dir)
    return None


def summary(stats):
    totals = stats.get("totals", {})
    lines = [
        f"round {stats.get('round_id')} [{stats.get('status')}]",
        f"  rows: {', '.join(stats.get('resolved_rows') or []) or 'none'}",
        f"  commits: {totals.get('commits', 0)}  fixes: {totals.get('fixes', 0)}  gate repairs: {totals.get('gate_repairs', 0)}",
        f"  OCR scans: {totals.get('scans', 0)}  attempts: {totals.get('ocr_attempts', 0)}  reserved tokens: {totals.get('ocr_reserved_tokens', 0)} (actual unavailable)",
        f"  OMP tokens: input={totals.get('omp_tokens', {}).get('input', 0)} output={totals.get('omp_tokens', {}).get('output', 0)} cacheRead={totals.get('omp_tokens', {}).get('cacheRead', 0)} cacheWrite={totals.get('omp_tokens', {}).get('cacheWrite', 0)} reasoning={totals.get('omp_tokens', {}).get('reasoningTokens', 0)} total={totals.get('omp_tokens', {}).get('totalTokens', 0)}",
        f"  OMP provider-reported cost: {totals.get('omp_cost', {}).get('total', 0)}  state cost: {totals.get('reported_state_cost', 0)}",
        f"  duration: {stats.get('duration_seconds')}s",
    ]
    return "\n".join(lines)


def aggregate(root: Path):
    rounds = []
    if not root.exists():
        return {"version": 1, "rounds": [], "aggregate": {}}
    for round_dir in sorted(p for p in root.iterdir() if p.is_dir() and (p / "state.json").exists()):
        stats = load_stats(round_dir)
        if stats:
            rounds.append(stats)
    totals = Counter()
    for stats in rounds:
        t = stats.get("totals", {})
        for key in ("scans", "ocr_attempts", "triage_runs", "triage_runs_total", "fixes", "fix_steps",
                    "confirmed_findings", "unconfirmed_findings", "gate_repairs", "push_attempts",
                    "commits", "rows_closed"):
            totals[key] += t.get(key, 0) or 0
        totals["ocr_reserved_tokens"] += t.get("ocr_reserved_tokens", 0) or 0
        totals["omp_cost"] += t.get("omp_cost", {}).get("total", 0.0) or 0.0
        for key in TOKEN_KEYS:
            totals["omp_tokens_" + key] += t.get("omp_tokens", {}).get(key, 0) or 0
    return {"version": 1, "rounds": rounds, "aggregate": dict(totals)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    p_init = sub.add_parser("init")
    p_init.add_argument("round_dir", type=Path)
    p_init.add_argument("--round-id", required=True)
    p_init.add_argument("--start-sha", required=True)
    p_init.add_argument("--selector-kind", required=True)
    p_init.add_argument("--selector-value", default="")
    p_init.add_argument("--rows-json", default="[]")
    p_init.add_argument("--limits-json", default="{}")
    p_init.add_argument("--ocr-json", default="{}")
    p_event = sub.add_parser("event")
    p_event.add_argument("round_dir", type=Path)
    p_event.add_argument("type")
    p_event.add_argument("data_json", nargs="?", default="{}")
    p_rebuild = sub.add_parser("rebuild")
    p_rebuild.add_argument("round_dir", type=Path)
    p_boot = sub.add_parser("bootstrap")
    p_boot.add_argument("round_dir", type=Path)
    p_show = sub.add_parser("show")
    p_show.add_argument("round_dir", type=Path)
    p_show.add_argument("--json", action="store_true")
    p_query = sub.add_parser("query")
    p_query.add_argument("temp_root", type=Path)
    p_query.add_argument("target", nargs="?", default="all")
    p_query.add_argument("--json", action="store_true")
    args = parser.parse_args()

    if args.command == "init":
        stats = init_round(args.round_dir, args)
        print(summary(stats))
    elif args.command == "event":
        data = json.loads(args.data_json or "{}")
        append_event(args.round_dir, args.type, data)
        rebuild(args.round_dir)
    elif args.command == "rebuild":
        print(json.dumps(rebuild(args.round_dir), indent=2))
    elif args.command == "bootstrap":
        print(json.dumps(bootstrap_round(args.round_dir), indent=2))
    elif args.command == "show":
        stats = load_stats(args.round_dir)
        if stats is None:
            raise SystemExit(f"factory-stats: no statistics in {args.round_dir}")
        if args.json:
            print(json.dumps(stats, indent=2))
        else:
            print(summary(stats))
    elif args.command == "query":
        if args.target == "all":
            result = aggregate(args.temp_root)
            if args.json:
                print(json.dumps(result, indent=2))
            else:
                for stats in result["rounds"]:
                    print(summary(stats))
                if not result["rounds"]:
                    print("factory-stats: no rounds")
        else:
            round_dir = args.temp_root / args.target
            stats = load_stats(round_dir)
            if stats is None:
                raise SystemExit(f"factory-stats: no round {args.target}")
            if args.json:
                print(json.dumps(stats, indent=2))
            else:
                print(summary(stats))


if __name__ == "__main__":
    main()
