#!/usr/bin/env python3
"""Claude Code usage for every saved account, as one JSON object on stdout.

Read by Services/System/ModelUsage/ClaudeProvider.qml. Accounts are the profiles kept
by the claude-account script (~/.local/share/claude-accounts/<name>/ with
credentials.json, oauthAccount.json and usage.json); without that store the live
login in ~/.claude is the only account.

For each account it reports:
  - the rate limits from https://api.anthropic.com/api/oauth/usage, fetched with the
    account's own access token (the live one for the active account, the stored one
    for the others) and cached in <profile>/usage.json, the same file claude-account
    list writes, so the two share the endpoint's tight rate limit. Tokens are never
    refreshed here: an inactive account whose stored token expired keeps its last
    cached limits, which the shell rolls over once their reset time has passed.
  - tokens and estimated cost for today, this week (Monday to Sunday) and this month,
    plus one value per day of the week, counted from the session transcripts in
    ~/.claude/projects. Claude Code writes a "session-owner" record with the account
    uuid when a session starts or resumes, which is how rows are split by account.
    Rows of each transcript are cached by size and mtime, so a run only re-reads the
    files that changed.
"""

import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
import pathlib
import re
import sys
import time
import urllib.error
import urllib.request

USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
LITELLM_URL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
ROWS_CACHE_VERSION = 1
HOME = pathlib.Path.home()


def parse_args(argv):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--store", default=os.environ.get("CLAUDE_ACCOUNTS_DIR", str(HOME / ".local/share/claude-accounts")))
    p.add_argument("--claude-dir", default=str(HOME / ".claude"))
    p.add_argument("--claude-json", default=str(HOME / ".claude.json"))
    p.add_argument("--cache-dir", default=str(HOME / ".cache/frostalia/claude-usage"))
    p.add_argument("--min-interval", type=int, default=300, help="seconds between usage requests per account")
    p.add_argument("--offline", action="store_true", help="no network: cached limits and prices only")
    return p.parse_args(argv)


def read_json(path, default=None):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json_atomic(path, data):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    # Owner only: usage.json sits in the account store next to the credentials
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump(data, f, separators=(",", ":"))
    os.replace(tmp, path)


def fingerprint(token):
    return hashlib.sha256(token.encode()).hexdigest()[:16] if token else ""


# --- accounts ---------------------------------------------------------------

def credentials_info(creds):
    """Token, expiry (ms) and plan from a Claude Code credentials file."""
    o = (creds or {}).get("claudeAiOauth") or {}
    return {
        "token": o.get("accessToken") or "",
        "expiresAtMs": o.get("expiresAt") or 0,
        "plan": o.get("subscriptionType") or "",
        "tier": o.get("rateLimitTier") or "",
    }


def discover_accounts(store, claude_dir, claude_json):
    """Saved claude-account profiles, or the live login when there are none.

    Each account: id, uuid, active, credentials (path of the file holding its token)
    and usageCache (where its last usage response is kept, None for the cache dir).
    """
    live_uuid = ((read_json(claude_json, {}) or {}).get("oauthAccount") or {}).get("accountUuid") or ""
    live_creds = str(pathlib.Path(claude_dir) / ".credentials.json")
    accounts = []
    store = pathlib.Path(store)
    if store.is_dir():
        for d in sorted(p for p in store.iterdir() if p.is_dir() and not p.name.startswith(".")):
            uuid = (read_json(d / "oauthAccount.json", {}) or {}).get("accountUuid") or ""
            active = bool(uuid) and uuid == live_uuid
            accounts.append({
                "id": d.name,
                "uuid": uuid,
                "active": active,
                "credentials": live_creds if active else str(d / "credentials.json"),
                "usageCache": str(d / "usage.json"),
            })
    if not accounts:
        accounts.append({"id": "default", "uuid": live_uuid, "active": True, "credentials": live_creds, "usageCache": None})
    return accounts


# --- rate limits ------------------------------------------------------------

def parse_limits(payload):
    """Usage payload (or a cached copy) -> [{kind, group, model, percent, resetAt, severity}].

    percent is 0-100. The `limits` list carries every window the plan is metered on,
    model-scoped weeks included; older payloads and claude-account's cache only have
    five_hour / seven_day.
    """
    if not isinstance(payload, dict):
        return []
    rows = []
    for item in payload.get("limits") or []:
        if not isinstance(item, dict):
            continue
        pct = item.get("percent_precise", item.get("percent"))
        if not isinstance(pct, (int, float)):
            continue
        scope = item.get("scope") or {}
        model = ((scope.get("model") or {}) if isinstance(scope, dict) else {}).get("display_name") or ""
        rows.append({
            "kind": item.get("kind") or "",
            "group": item.get("group") or "",
            "model": model,
            "percent": float(pct),
            "resetAt": item.get("resets_at") or "",
            "severity": item.get("severity") or "normal",
        })
    if rows:
        return rows
    for key, kind, group in (("five_hour", "session", "session"), ("seven_day", "weekly_all", "weekly")):
        b = payload.get(key)
        if isinstance(b, dict) and isinstance(b.get("utilization"), (int, float)):
            rows.append({
                "kind": kind,
                "group": group,
                "model": "",
                "percent": float(b.get("utilization_precise", b["utilization"])),
                "resetAt": b.get("resets_at") or "",
                "severity": "normal",
            })
    return rows


def retry_after_seconds(value, now):
    value = (value or "").strip()
    if value.isdigit():
        return int(value)
    try:
        from email.utils import parsedate_to_datetime
        return max(0, int(parsedate_to_datetime(value).timestamp() - now))
    except (TypeError, ValueError):
        return 0


def probe_decision(account, creds, cache, state, now, min_interval, offline):
    """Whether to call the usage endpoint for an account now, and the status otherwise.

    Returns (should_fetch, status). status is "" when the cached limits are current,
    "expired" when the token is past its expiry (or was rejected), "rate-limited"
    while backing off after a 429, "no-credentials" without a token.
    """
    info = credentials_info(creds)
    if not info["token"]:
        return False, "no-credentials"
    fp = fingerprint(info["token"])
    if state.get("rejected") == fp:
        return False, "expired"
    if info["expiresAtMs"] and info["expiresAtMs"] <= now * 1000:
        return False, "expired"
    if now < (state.get("nextProbeAt") or 0):
        return False, state.get("status") or ""
    fetched = (cache or {}).get("fetched_at") or 0
    if now - fetched < min_interval or offline:
        return False, ""
    return True, ""


def fetch_usage(token, timeout=8):
    """(status code, body dict or None, retry-after header)"""
    req = urllib.request.Request(USAGE_URL, headers={
        "Authorization": f"Bearer {token}",
        "anthropic-beta": "oauth-2025-04-20",
        "Accept": "application/json",
        "User-Agent": "frostalia-shell",
    })
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}"), ""
    except urllib.error.HTTPError as e:
        return e.code, None, e.headers.get("retry-after", "") if e.headers else ""
    except (OSError, ValueError):
        return 0, None, ""


def apply_response(code, body, retry_after, token, cache, state, now, min_interval):
    """Fold a usage response into (cache, state, status). The cache keeps claude-account's
    {fetched_at, five_hour, seven_day} shape and adds `limits`."""
    state = dict(state)
    if code == 200 and isinstance(body, dict) and parse_limits(body):
        cache = {"fetched_at": int(now), "five_hour": body.get("five_hour"), "seven_day": body.get("seven_day"), "limits": body.get("limits")}
        state.pop("rejected", None)
        state.update(nextProbeAt=0, status="")
        return cache, state, ""
    if code in (401, 403):
        state.update(rejected=fingerprint(token), status="expired")
        return cache, state, "expired"
    if code == 429:
        state.update(nextProbeAt=now + max(min_interval, retry_after_seconds(retry_after, now)), status="rate-limited")
        return cache, state, "rate-limited"
    # Network error or unexpected body: try again on the next interval
    state.update(nextProbeAt=now + min_interval, status="")
    return cache, state, "unavailable"


def account_usage(account, args, states, now):
    creds = read_json(account["credentials"], {})
    cache_path = account["usageCache"] or str(pathlib.Path(args.cache_dir) / f"usage-{account['id']}.json")
    cache = read_json(cache_path, None)
    state = states.get(account["id"], {})
    should, status = probe_decision(account, creds, cache, state, now, args.min_interval, args.offline)
    if should:
        token = credentials_info(creds)["token"]
        code, body, retry_after = fetch_usage(token)
        new_cache, state, status = apply_response(code, body, retry_after, token, cache, state, now, args.min_interval)
        if new_cache is not cache:
            cache = new_cache
            try:
                write_json_atomic(cache_path, cache)
            except OSError:
                pass
    info = credentials_info(creds)
    return {
        "id": account["id"],
        "uuid": account["uuid"],
        "active": account["active"],
        "plan": info["plan"],
        "tier": info["tier"],
        "status": status,
        "fetchedAtMs": int(((cache or {}).get("fetched_at") or 0) * 1000),
        "limits": parse_limits(cache),
    }, state


# --- transcripts ------------------------------------------------------------

def transcript_rows(lines):
    """Assistant rows of one transcript: [epoch_s, model, input, output, cache_read,
    cache_write, session, message_id, account]. account is the uuid of the last
    session-owner record above the row ("" when none)."""
    rows = []
    owner = ""
    for line in lines:
        if '"session-owner"' in line:
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if rec.get("type") == "session-owner":
                owner = str(rec.get("accountUuid") or "")
            continue
        if '"assistant"' not in line or '"usage"' not in line:
            continue
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if rec.get("type") != "assistant":
            continue
        msg = rec.get("message") or {}
        u = msg.get("usage") or {}
        ts = parse_timestamp(rec.get("timestamp"))
        if ts is None or not isinstance(u, dict):
            continue
        rows.append([
            ts,
            str(msg.get("model") or "unknown"),
            int(u.get("input_tokens") or 0),
            int(u.get("output_tokens") or 0),
            int(u.get("cache_read_input_tokens") or 0),
            int(u.get("cache_creation_input_tokens") or 0),
            str(rec.get("sessionId") or ""),
            str(msg.get("id") or ""),
            owner,
        ])
    return rows


def parse_timestamp(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        return int(datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp())
    except ValueError:
        return None


def collect_rows(projects_dir, cache_path, since_epoch):
    """Rows of every transcript modified since `since_epoch`, re-reading only changed files."""
    cache = read_json(cache_path, {}) or {}
    files = cache.get("files") if cache.get("version") == ROWS_CACHE_VERSION else None
    files = files or {}
    fresh = {}
    rows = []
    changed = False
    for path in pathlib.Path(projects_dir).rglob("*.jsonl"):
        try:
            st = path.stat()
        except OSError:
            continue
        if st.st_mtime < since_epoch:
            continue
        key = str(path)
        stamp = f"{st.st_size}-{st.st_mtime_ns}"
        entry = files.get(key)
        if not entry or entry.get("stamp") != stamp:
            try:
                with open(path, encoding="utf-8", errors="replace") as f:
                    entry = {"stamp": stamp, "rows": transcript_rows(f)}
            except OSError:
                continue
            changed = True
        fresh[key] = entry
        rows.extend(entry["rows"])
    if changed or len(fresh) != len(files):
        try:
            write_json_atomic(cache_path, {"version": ROWS_CACHE_VERSION, "files": fresh})
        except OSError:
            pass
    return rows


def dedupe_rows(rows):
    """One row per message id. Claude Code writes a response as several lines sharing
    the id; output_tokens grows while it streams, so the largest copy wins. Every row
    takes its session's owner when it has none of its own (subagent transcripts)."""
    session_owner = {}
    for r in rows:
        if r[8]:
            session_owner[r[6]] = r[8]
    best = {}
    loose = []
    for r in rows:
        if not r[8] and r[6] in session_owner:
            r = r[:8] + [session_owner[r[6]]]
        if not r[7]:
            loose.append(r)
        elif r[7] not in best or r[3] > best[r[7]][3]:
            best[r[7]] = r
    return list(best.values()) + loose


# --- prices -----------------------------------------------------------------

def load_prices(cache_path, today, offline):
    """{model: [input, output, cache_read, cache_write] USD per token}, refreshed daily."""
    cache = read_json(cache_path, None)
    if cache and (cache.get("updated") == today or offline):
        return cache.get("models") or {}
    if offline:
        return {}
    try:
        with urllib.request.urlopen(urllib.request.Request(LITELLM_URL, headers={"User-Agent": "frostalia-shell"}), timeout=10) as r:
            models = extract_prices(json.loads(r.read()))
        if models:
            write_json_atomic(cache_path, {"updated": today, "models": models})
            return models
    except (OSError, ValueError):
        pass
    return (cache or {}).get("models") or {}


def extract_prices(table):
    models = {}
    for key, v in (table or {}).items():
        if not re.fullmatch(r"claude-[a-z0-9.-]+", key) or not isinstance(v, dict):
            continue
        inp = v.get("input_cost_per_token")
        if not isinstance(inp, (int, float)) or inp <= 0:
            continue
        models[key] = [inp, v.get("output_cost_per_token") or 0, v.get("cache_read_input_token_cost") or 0, v.get("cache_creation_input_token_cost") or 0]
    return models


def model_key(model):
    """"claude-opus-4-5-20251101" -> "claude-opus-4-5"."""
    return re.sub(r"-\d{8}$", "", model or "")


def model_family(model):
    parts = model_key(model).split("-")
    return parts[1] if len(parts) > 2 and parts[0] == "claude" else ""


def version_tuple(key):
    return tuple(int(n) for n in re.findall(r"\d+", key))


def price_for(model, prices):
    """Prices of the model itself, else of the newest priced model of its family."""
    key = model_key(model)
    if key in prices:
        return prices[key]
    family = model_family(model)
    if not family:
        return None
    same = [k for k in prices if model_family(k) == family and not re.search(r"\d{8}$", k)]
    return prices[max(same, key=version_tuple)] if same else None


# --- aggregation ------------------------------------------------------------

def week_dates(today):
    monday = today - datetime.timedelta(days=today.weekday())
    return [monday + datetime.timedelta(days=i) for i in range(7)]


def empty_totals():
    return {"today": 0, "week": 0, "month": 0, "todayCost": 0.0, "weekCost": 0.0, "monthCost": 0.0, "daily": [0] * 7, "dailyCost": [0.0] * 7, "models": {}, "weekSessions": 0}


def aggregate(rows, today, prices, tz=None):
    """Totals per account uuid ("" = not attributed) over the calendar week and month."""
    dates = week_dates(today)
    week_start, month_start = dates[0], today.replace(day=1)
    out = {}
    sessions = {}
    for r in rows:
        day = datetime.datetime.fromtimestamp(r[0], tz).date()
        if day < min(week_start, month_start) or day > today:
            continue
        tokens = r[2] + r[3] + r[4] + r[5]
        if tokens <= 0:
            continue
        t = out.setdefault(r[8], empty_totals())
        p = price_for(r[1], prices)
        cost = (r[2] * p[0] + r[3] * p[1] + r[4] * p[2] + r[5] * p[3]) if p else 0.0
        if day >= month_start:
            t["month"] += tokens
            t["monthCost"] += cost
        if day >= week_start:
            i = (day - week_start).days
            t["week"] += tokens
            t["weekCost"] += cost
            t["daily"][i] += tokens
            t["dailyCost"][i] += cost
            name = model_key(r[1])
            t["models"][name] = t["models"].get(name, 0) + tokens
            sessions.setdefault(r[8], set()).add(r[6])
        if day == today:
            t["today"] += tokens
            t["todayCost"] += cost
    for k, s in sessions.items():
        out[k]["weekSessions"] = len(s)
    return out


def merge_totals(parts):
    total = empty_totals()
    for t in parts:
        for k in ("today", "week", "month", "todayCost", "weekCost", "monthCost", "weekSessions"):
            total[k] += t[k]
        for i in range(7):
            total["daily"][i] += t["daily"][i]
            total["dailyCost"][i] += t["dailyCost"][i]
        for m, v in t["models"].items():
            total["models"][m] = total["models"].get(m, 0) + v
    return total


def build_report(accounts, totals_by_uuid, today, priced):
    known = {a["uuid"] for a in accounts if a["uuid"]}
    if len(accounts) == 1:
        # One account: every row is its own, attributed or not
        accounts[0]["tokens"] = merge_totals(totals_by_uuid.values())
        other = empty_totals()
    else:
        for a in accounts:
            a["tokens"] = totals_by_uuid.get(a["uuid"], empty_totals()) if a["uuid"] else empty_totals()
        other = merge_totals(t for u, t in totals_by_uuid.items() if u not in known)
    return {
        "generatedAtMs": int(time.time() * 1000),
        "weekStart": week_dates(today)[0].isoformat(),
        "today": today.isoformat(),
        "priced": priced,
        "accounts": accounts,
        "unattributed": other,
        "total": merge_totals(totals_by_uuid.values()),
    }


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    cache_dir = pathlib.Path(args.cache_dir)
    now = time.time()
    today = datetime.date.today()

    accounts = discover_accounts(args.store, args.claude_dir, args.claude_json)
    state_path = cache_dir / "state.json"
    states = read_json(state_path, {}) or {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(accounts))) as pool:
        results = list(pool.map(lambda a: account_usage(a, args, states, now), accounts))
    report_accounts = [r[0] for r in results]
    new_states = {r[0]["id"]: r[1] for r in results}
    if new_states != states:
        try:
            write_json_atomic(state_path, new_states)
        except OSError:
            pass

    since = datetime.datetime.combine(min(week_dates(today)[0], today.replace(day=1)), datetime.time()).timestamp()
    rows = dedupe_rows(collect_rows(pathlib.Path(args.claude_dir) / "projects", cache_dir / "rows.json", since))
    prices = load_prices(cache_dir / "prices.json", today.isoformat(), args.offline)
    report = build_report(report_accounts, aggregate(rows, today, prices), today, bool(prices))
    json.dump(report, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
