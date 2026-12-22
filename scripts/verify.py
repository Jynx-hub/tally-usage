#!/usr/bin/env python3
"""Independent check of Tally's per-day numbers for Claude Code and Codex.

Reads the same logs with Python (no shared code with the app), applies the same dedupe and pricing
rules, and compares every day against `Tally --scan-once --dump-days N`.
Needs ripgrep, and zstd for Codex (`brew install ripgrep zstd`).

    python3 -I scripts/verify.py [days] [path/to/Tally.app]    # default: 30 /Applications/Tally.app

Set TALLY_DATA_DIR to an empty folder to leave your real history alone.
"""
import datetime
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
DAYS = int(sys.argv[1]) if len(sys.argv) > 1 else 30
APP = sys.argv[2] if len(sys.argv) > 2 else "/Applications/Tally.app"
APP_BIN = os.path.join(APP, "Contents/MacOS/Tally")
PRICING = os.path.join(APP, "Contents/Resources/pricing.json")
DATA = os.environ.get("TALLY_DATA_DIR") or os.path.join(HOME, "Library/Application Support/Tally")
OVERRIDES = os.path.join(DATA, "price-overrides.json")


def roots():
    names = [".claude", ".config/claude"] + sorted(n for n in os.listdir(HOME) if n.startswith(".claude-"))
    return [p for p in (os.path.join(HOME, n, "projects") for n in names) if os.path.isdir(p)]


def num(d, k):
    v = d.get(k)
    return int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else 0


def counts(u):
    create = num(u, "cache_creation_input_tokens")
    cc5, cc1 = create, 0
    split = u.get("cache_creation")
    if isinstance(split, dict):
        e5, e1 = num(split, "ephemeral_5m_input_tokens"), num(split, "ephemeral_1h_input_tokens")
        if e5 + e1 > 0:
            cc1 = e1
            cc5 = create - e1 if create >= e1 else e5
    return [num(u, "input_tokens"), num(u, "output_tokens"), num(u, "cache_read_input_tokens"), cc5, cc1]


def parse_ts(s):
    if not isinstance(s, str) or len(s) < 19:
        return None
    try:
        return int(datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())
    except ValueError:
        return None


def collect_claude():
    """key -> row, merged the way the app's upsert does (max per count, earliest ts)."""
    best = {}
    cmd = ["rg", "--no-config", "--no-ignore", "--null", "--byte-offset", "--no-line-number", "--with-filename", "--glob", "*.jsonl",
           "--no-messages", '"usage"', *roots()]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    for raw in proc.stdout:
        path, _, rest = raw.partition(b"\0")
        offset, _, line = rest.partition(b":")
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if not isinstance(o, dict) or o.get("type") != "assistant":
            continue
        msg = o.get("message")
        if not isinstance(msg, dict) or not isinstance(msg.get("usage"), dict):
            continue
        model = msg.get("model")
        if not isinstance(model, str) or model == "<synthetic>":
            continue
        ts = parse_ts(o.get("timestamp"))
        if ts is None:
            continue
        u = msg["usage"]
        c = counts(u)
        its = u.get("iterations")
        if isinstance(its, list) and len(its) > 1:
            c = [sum(x) for x in zip(*(counts(i) for i in its if isinstance(i, dict)))]
        if sum(c) == 0:
            continue
        mid, rid = msg.get("id"), o.get("requestId")
        if isinstance(mid, str) and isinstance(rid, str):
            key = f"{mid}:{rid}"
        elif isinstance(mid, str):
            key = mid
        else:
            key = f"{path.decode()}:{int(offset)}"
        speed = u.get("speed") if isinstance(u.get("speed"), str) else "standard"
        row = best.get(key)
        if row is None:
            best[key] = {"ts": ts, "model": model, "speed": speed, "c": c}
        else:
            row["ts"] = min(row["ts"], ts)
            row["c"] = [max(a, b) for a, b in zip(row["c"], c)]
    proc.wait()
    return best


def codex_files():
    for home in [".codex"] + sorted(n for n in os.listdir(HOME) if n.startswith(".codex-")):
        for name in ("sessions", "archived_sessions"):
            for folder, _, names in os.walk(os.path.join(HOME, home, name)):
                yield from (os.path.join(folder, n) for n in names if n.endswith((".jsonl", ".jsonl.zst")))


def codex_session(path):
    """(id, parent id, rows). A row is one request: totals so far (or response ID) and its own counts."""
    if path.endswith(".zst"):
        data = subprocess.run(["zstd", "-dcq", path], capture_output=True, check=True).stdout
    else:
        with open(path, "rb") as f:
            data = f.read()
    sid = parent = model = None
    speed, rows, records = "standard", {}, False
    for raw in data.split(b"\n"):
        if not re.search(rb'"(session_meta|turn_context|token_count|token_usage_record|thread_settings_applied)"', raw):
            continue
        try:
            o = json.loads(raw)
        except ValueError:
            continue
        p, kind = o.get("payload"), o.get("type")
        if not isinstance(p, dict):
            continue
        if kind == "session_meta":
            sid, parent = p.get("id"), p.get("forked_from_id")
        elif kind == "turn_context":
            model = p.get("model") or model
        elif kind == "event_msg" and p.get("type") == "thread_settings_applied":
            tier = (p.get("thread_settings") or {}).get("service_tier")
            if tier:
                speed = tier if tier == "ultrafast" else "fast" if tier in ("priority", "fast") else "standard"
        elif kind == "token_usage_record":
            records = True
            use, key = p["usage"], p["response_id"]
        if kind == "event_msg" and p.get("type") == "token_count" and p.get("info") and not records:
            total = p["info"]["total_token_usage"]
            use, key = p["info"]["last_token_usage"], tuple(total[k] for k in ("input_tokens", "cached_input_tokens", "output_tokens"))
        elif kind != "token_usage_record":
            continue
        read, write = num(use, "cached_input_tokens"), num(use, "cache_write_input_tokens")
        c = [num(use, "input_tokens") - read - write, num(use, "output_tokens"), read, write, 0]
        rows.setdefault(key, {"ts": parse_ts(o["timestamp"]), "model": model, "speed": speed, "c": c})
    return sid, parent, rows


def collect_codex():
    """Every request once. A forked session repeats its parent's first requests, so those are dropped."""
    sessions = {}
    for path in codex_files():
        sid, parent, rows = codex_session(path)
        sessions[sid] = (parent, rows)
    best = {}
    for sid, (parent, rows) in sessions.items():
        copied = sessions[parent][1] if parent in sessions else {}
        for key, row in rows.items():
            if key not in copied and sum(row["c"]) > 0:
                best[key if isinstance(key, str) else (sid, key)] = row
    return best


def prices():
    with open(PRICING) as f:
        table = json.load(f)
    if os.path.exists(OVERRIDES):
        with open(OVERRIDES) as f:
            user = json.load(f)
        table["models"].update(user.pop("models", {}))
        table.update(user)
    return table


def price_for(table, model):
    if model in table["models"]:
        return table["models"][model]
    name = model.split("/")[-1]
    if name.startswith("claude-"):
        name = name.replace(".", "-")
    return table["models"].get(re.sub(r"-(\d{8}|\d{4}-\d{2}-\d{2})$", "", name))


def cost(table, row, day):
    p = price_for(table, row["model"])
    if p is None:
        return 0.0
    inp, out, cr, cc5, cc1 = row["c"]
    rates = p
    if p.get("next") and day.isoformat() >= p["next"]["from"]:
        rates = p["next"]
    if p.get("long") and inp + cr + cc5 + cc1 > p["long"].get("above", table["longPromptThreshold"]):
        rates = p["long"]
    rate_in, rate_out, rate_cr = rates["input"], rates["output"], rates["cacheRead"]
    dollars = (inp * rate_in + cc5 * rate_in * table["cacheWrite5mMultiplier"]
               + cc1 * rate_in * table["cacheWrite1hMultiplier"] + cr * rate_cr + out * rate_out)
    factor = p.get("fastMultiplier", 1)
    if row["speed"] == "fast":
        dollars *= factor
    elif row["speed"] == "ultrafast":
        u = p.get("ultrafast")
        if u:
            factor = u["next"]["multiplier"] if u.get("next") and day.isoformat() >= u["next"]["from"] else u["multiplier"]
        dollars *= factor
    return dollars / 1_000_000


def main():
    app = subprocess.run([APP_BIN, "--scan-once", "--dump-days", str(DAYS)], capture_output=True, text=True, check=True)
    lines = [json.loads(l) for l in app.stdout.splitlines() if l.strip()]
    readers = {"claude": collect_claude, "codex": collect_codex}
    tally = {(d["tool"], d["day"]): d for d in lines if d["tool"] in readers}
    table = prices()
    start = datetime.date.today() - datetime.timedelta(days=DAYS - 1)

    ref = {}
    for tool, row in ((tool, row) for tool, reader in readers.items() for row in reader().values()):
        day = datetime.datetime.fromtimestamp(row["ts"]).date()
        if day < start:
            continue
        d = ref.setdefault((tool, day.isoformat()), {"cost": 0.0, "input": 0, "output": 0, "cacheWrite": 0, "cacheRead": 0, "requests": 0})
        inp, out, cr, cc5, cc1 = row["c"]
        d["cost"] += cost(table, row, day)
        d["input"] += inp
        d["output"] += out
        d["cacheRead"] += cr
        d["cacheWrite"] += cc5 + cc1
        d["requests"] += 1

    today = datetime.date.today().isoformat()
    worst = 0.0
    mismatched = []
    print(f"{'tool':<8}{'day':<12}{'tally $':>12}{'reference $':>14}{'diff':>10}  requests  tokens")
    for tool, day in sorted(set(tally) | set(ref)):
        t, r = tally.get((tool, day), {}), ref.get((tool, day), {})
        diff = t.get("cost", 0) - r.get("cost", 0)
        same_counts = all(t.get(k, 0) == r.get(k, 0) for k in ("input", "output", "cacheWrite", "cacheRead", "requests"))
        flag = "ok" if abs(diff) < 0.01 and same_counts else ("live" if day == today else "MISMATCH")
        if day != today:
            worst = max(worst, abs(diff))
            if flag == "MISMATCH":
                mismatched.append(f"{tool} {day}")
        print(f"{tool:<8}{day:<12}{t.get('cost', 0):>12.2f}{r.get('cost', 0):>14.2f}{diff:>10.4f}  "
              f"{t.get('requests', 0):>4}/{r.get('requests', 0):<4} {flag}")
    print(f"\nlargest difference on a closed day: ${worst:.4f}; mismatched days: {mismatched or 'none'}")
    print("('live' = today; a session writing its log right now can add requests between the two reads)")
    sys.exit(1 if mismatched else 0)


if __name__ == "__main__":
    main()
