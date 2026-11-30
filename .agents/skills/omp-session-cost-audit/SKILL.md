---
name: omp-session-cost-audit
description: "Measure and compare OMP session API cost from session JSONL (main, __advisor, subagents) and verify cost-knob changes."
---

# Audit OMP Session API Cost

> **When NOT to load:** General codebase tasks unrelated to OMP session cost or `config.yml` tuning. Store personal provider tariffs, peak schedules, and local budget targets in gitignored `.agents/skills/personal-*/SKILL.md` or `AGENTS.local.md`, never in this tracked file.

Use when auditing why an OMP session cost what it did, comparing sessions before/after a config change, or verifying `advisor.reviewInterval`, `statusLine`, or `RULES.md` edits took effect.

## Where the Data Lives

- **Main transcript:** `~/.omp/agent/sessions/<project>/<session-id>.jsonl`. Assistant messages carry `usage` (`input`, `output`, `cacheRead`, `cacheWrite`, `cost.*`) and `contextSnapshot`.
- **Artifacts dir (sibling directory):** Same path with `.jsonl` stripped: `~/.omp/agent/sessions/<project>/<session-id>/`. Holds `__advisor.jsonl` (advisor turns; named advisors use `__advisor.<slug>.jsonl`) and `<AgentName>.jsonl` per subagent. Scanning the parent directory silently mixes *other* sessions' numbers.
- **Advisors:** `reviewMode: turn` reviews every tool-call round (`advisor requests ≈ primary requests`) unless `advisor.reviewInterval` or a `WATCHDOG.yml` roster entry spaces them out.
- **Tariff cache:** `~/.omp/agent/models.db` → `model_cache` holds model rates and any off-peak multiplier schedule. If checking peak vs. off-peak splits, pass `PEAK_INPUT_RATE` (cost per input token above which a request counts as peak) via env rather than hardcoding provider rates here.
- **Settings & status-line verification:** `omp config list` prints registered keys (`omp config get <key>` only accepts leaf keys); `omp gallery --surface=segment --segment cost --plain` renders a single status-line segment without a TUI.

## Read-Only Audit Script

```bash
python3 - <<'PY'
import json, os, glob
root = os.path.expanduser("~/.omp/agent/sessions")
cands = [f for f in glob.glob(root + "/*/*.jsonl") if not os.path.basename(f).startswith("__")]
main = max(cands, key=os.path.getmtime)                      # newest; or set explicit path
art = os.path.join(os.path.dirname(main), os.path.basename(main)[:-6])   # SIBLING dir
peak_rate = float(os.environ.get("PEAK_INPUT_RATE", "0"))

def scan(p):
    r = dict(req=0, cost=0.0, inp=0, cr=0, out=0, calls=0, peak=0, priced=0)
    for line in open(p, errors="replace"):
        line = line.strip()
        if not line: continue
        try: o = json.loads(line)
        except Exception: continue
        if o.get("type") != "message" or o["message"].get("role") != "assistant": continue
        m = o["message"]; u = m.get("usage") or {}; c = u.get("cost") or {}
        r["req"] += 1; r["cost"] += c.get("total", 0)
        r["inp"] += u.get("input", 0); r["cr"] += u.get("cacheRead", 0); r["out"] += u.get("output", 0)
        r["calls"] += sum(1 for x in (m.get("content") or []) if x.get("type") == "toolCall")
        if peak_rate > 0 and u.get("input"):
            r["priced"] += 1
            if c.get("input", 0) / u["input"] > peak_rate: r["peak"] += 1
    return r

m = scan(main)
adv = os.path.join(art, "__advisor.jsonl")
a = scan(adv) if os.path.exists(adv) else None
subs = [scan(f) for f in glob.glob(art + "/*.jsonl") if not os.path.basename(f).startswith("__")]
print(os.path.basename(main))
peak_str = f" peak={m['peak']/max(m['priced'],1)*100:.0f}%" if peak_rate > 0 else ""
print(f"  main reqs={m['req']} calls/req={m['calls']/max(m['req'],1):.2f} "
      f"meanPrompt={(m['inp']+m['cr'])/max(m['req'],1):,.0f} out={m['out']:,}{peak_str} ${m['cost']:.3f}")
if a: print(f"  advisor reqs={a['req']} ratio={a['req']/max(m['req'],1):.2f} ${a['cost']:.3f}")
if subs: print(f"  subs files={len(subs)} reqs={sum(s['req'] for s in subs)} ${sum(s['cost'] for s in subs):.3f}")
print(f"  TOTAL ${m['cost'] + (a['cost'] if a else 0) + sum(s['cost'] for s in subs):.3f}")
PY
```

## Reading the Numbers

- **`calls/req` near 1** indicates one tool call per round-trip, re-sending the prompt on every step. Batching 2–4 independent tool calls per turn reduces total spend fastest.
- **`meanPrompt × reqs`** reflects context weight. System/repo docs (`AGENTS.md`) normally hit prompt cache; oversized tool results (raw dumps, re-reading whole files) increase fresh input tokens.
- **Advisors bill separately:** Always add `__advisor.jsonl` and subagent files when reconciling session spend.

## Verifying Config Edits

1. Parse `~/.omp/agent/config.yml` with PyYAML (`yaml.safe_load`) to ensure valid syntax.
2. Run `omp config list | grep -E 'advisor|statusLine'` to confirm OMP recognizes the keys.
3. Verify sticky `~/.omp/agent/RULES.md` changes in a fresh session (`omp -p --thinking off --cwd /tmp "..."`).
4. Check status-line rendering with `omp gallery --segment cost`.
