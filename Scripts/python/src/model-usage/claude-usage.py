#!/usr/bin/env python3
"""Claude Code usage for every saved account, as one JSON object on stdout.

Read by Services/System/ModelUsage/ClaudeProvider.qml. Accounts are the profiles kept
by the account-claude script (~/.local/share/claude-accounts/<name>/ with
credentials.json, oauthAccount.json and usage.json); without that store the live
login in ~/.claude is the only account.

For each account it reports:
  - the rate limits from https://api.anthropic.com/api/oauth/usage, fetched with the
    account's own access token (the live one for the active account, the stored one
    for the others) and cached in <profile>/usage.json, the same file account-claude
    list writes, so the two share the endpoint's tight rate limit. Tokens are never
    refreshed here: an inactive account whose stored token expired keeps its last
    cached limits, which the shell rolls over once their reset time has passed.
  - tokens and estimated cost for today, this week (Monday to Sunday) and this month,
    plus one value per day of the week, counted from the session transcripts in
    ~/.claude/projects. Claude Code writes a "session-owner" record with the account
    uuid when a session starts or resumes, which is how rows are split by account.
    Rows of each transcript are cached by size and mtime, so a run only re-reads the
    files that changed.

Each run also adds the counted days to the spending history (--db, see usage_common.py).
"""

import argparse
import concurrent.futures
import datetime
import json
import os
import pathlib
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import usage_common  # noqa: E402
from usage_common import (  # noqa: E402,F401  (re-exported for the tests)
    HOME, aggregate, build_report, empty_totals, fingerprint, merge_totals, model_family, model_key,
    parse_timestamp, price_for, read_json, record_report, retry_after_seconds, version_tuple, week_dates, window_start,
    write_json_atomic,
)

USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
CLAUDE_MODELS = r"claude-[a-z0-9.-]+"


def parse_args(argv):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--store", default=os.environ.get("CLAUDE_ACCOUNTS_DIR", str(HOME / ".local/share/claude-accounts")))
    p.add_argument("--claude-dir", default=str(HOME / ".claude"))
    p.add_argument("--claude-json", default=str(HOME / ".claude.json"))
    p.add_argument("--cache-dir", default=str(HOME / ".cache/frostalia/claude-usage"))
    p.add_argument("--min-interval", type=int, default=300, help="seconds between usage requests per account")
    p.add_argument("--offline", action="store_true", help="no network: cached limits and prices only")
    p.add_argument("--db", default=usage_common.DEFAULT_DB, help="SQLite spending history")
    return p.parse_args(argv)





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
    """Saved account-claude profiles, or the live login when there are none.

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
    model-scoped weeks included; older payloads and account-claude's cache only have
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
    """Fold a usage response into (cache, state, status). The cache keeps account-claude's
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




def collect_rows(projects_dir, cache_path, since_epoch):
    """Rows of every transcript modified since `since_epoch`, re-reading only changed files."""
    return usage_common.collect_rows(projects_dir, cache_path, since_epoch, transcript_rows)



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

# --- prices -----------------------------------------------------------------

def load_prices(cache_path, today, offline):
    """{model: [input, output, cache_read, cache_write] USD per token}, refreshed daily."""
    return usage_common.load_prices(cache_path, today, offline, CLAUDE_MODELS)


def extract_prices(table):
    return usage_common.extract_prices(table, CLAUDE_MODELS)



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

    since = datetime.datetime.combine(window_start(today), datetime.time()).timestamp()
    rows = dedupe_rows(collect_rows(pathlib.Path(args.claude_dir) / "projects", cache_dir / "rows.json", since))
    prices = load_prices(cache_dir / "prices.json", today.isoformat(), args.offline)
    report = build_report(report_accounts, aggregate(rows, today, prices), today, bool(prices))
    record_report(args.db, "claude", rows, report_accounts, today, prices)
    json.dump(report, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
