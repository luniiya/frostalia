#!/usr/bin/env python3
"""Codex CLI usage for every saved account, as one JSON object on stdout.

Read by Services/System/ModelUsage/CodexProvider.qml. Accounts are the profiles kept
by the account-codex script (~/.local/share/codex-accounts/<name>/ with auth.json and
usage.json); without that store the live login in ~/.codex is the only account. An
account is identified by the ChatGPT user and workspace ids in its id_token, so a
profile matches the live login whatever it is called.

For each account it reports:
  - the rate limits from https://chatgpt.com/backend-api/wham/usage, fetched with the
    account's own access token (the live one for the active account, the stored one
    for the others) and cached in <profile>/usage.json, the file account-codex list
    writes. Tokens are never refreshed here (Codex refresh tokens are single use): an
    inactive account whose stored token expired keeps its last cached limits.
  - tokens and estimated API cost for today, this week and this month, plus one value
    per day of the week, counted from the token_usage_record lines of the session files
    in ~/.codex/sessions and ~/.codex/archived_sessions, and in every per-account Codex
    home under ~/.config/codex-accounts/homes (codex-mgr's isolated CODEX_HOMEs). A turn
    in such a home is billed to the login it holds; a turn in ~/.codex to the account
    live at that time per the switch log account-codex keeps (live.jsonl in the store),
    else to the session's creator.

Each run also adds the counted days to the spending history (--db, see usage_common.py).
"""

import argparse
import base64
import bisect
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
from usage_common import (  # noqa: E402
    HOME, aggregate, build_report, fingerprint, parse_timestamp, read_json, record_report, retry_after_seconds,
    window_start, write_json_atomic,
)

USAGE_URL = "https://chatgpt.com/backend-api/wham/usage"
CODEX_MODELS = r"(gpt-[a-z0-9.-]+|codex-[a-z0-9.-]+|o\d[a-z0-9.-]*)"
AUTH_CLAIMS = "https://api.openai.com/auth"


def parse_args(argv):
    codex_home = os.environ.get("CODEX_HOME") or str(HOME / ".codex")
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--store", default=os.environ.get("CODEX_ACCOUNTS_DIR", str(HOME / ".local/share/codex-accounts")))
    p.add_argument("--codex-dir", default=codex_home)
    p.add_argument("--homes", default=os.environ.get("CODEX_HOMES_DIR", str(HOME / ".config/codex-accounts/homes")),
                   help="folder of per-account Codex homes (one CODEX_HOME per subfolder, as codex-mgr makes them)")
    p.add_argument("--cache-dir", default=str(HOME / ".cache/frostalia/codex-usage"))
    p.add_argument("--min-interval", type=int, default=120, help="seconds between usage requests per account")
    p.add_argument("--offline", action="store_true", help="no network: cached limits and prices only")
    p.add_argument("--db", default=usage_common.DEFAULT_DB, help="SQLite spending history")
    return p.parse_args(argv)


# --- accounts ---------------------------------------------------------------

def jwt_claims(token):
    """Payload of a JWT, {} when it isn't one. The signature is not checked: the token
    only says which of the user's own accounts a file holds."""
    try:
        part = token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except (AttributeError, IndexError, ValueError):
        return {}


def account_key(user_id, workspace_id):
    return f"chatgpt:{user_id}:{workspace_id}" if user_id and workspace_id else ""


def auth_info(auth):
    """Token, workspace id, expiry (s), plan, email and account key of a Codex auth.json."""
    auth = auth or {}
    tokens = auth.get("tokens") or {}
    claims = jwt_claims(tokens.get("id_token") or "")
    a = claims.get(AUTH_CLAIMS) or {}
    access = tokens.get("access_token") or ""
    return {
        "token": access,
        "workspace": tokens.get("account_id") or a.get("chatgpt_account_id") or "",
        "expiresAt": jwt_claims(access).get("exp") or 0,
        "plan": a.get("chatgpt_plan_type") or ("api" if auth.get("auth_mode") == "apikey" else ""),
        "email": claims.get("email") or "",
        "key": account_key(a.get("chatgpt_user_id") or a.get("user_id"), a.get("chatgpt_account_id")),
    }


def discover_accounts(store, codex_dir):
    """Saved account-codex profiles, or the live login when there are none.

    Each account: id, uuid (the account key rows are matched on), active, auth (path of
    the file holding its token) and usageCache (None for the cache dir).
    """
    live_auth = str(pathlib.Path(codex_dir) / "auth.json")
    live_key = auth_info(read_json(live_auth, {}))["key"]
    accounts = []
    store = pathlib.Path(store)
    if store.is_dir():
        for d in sorted(p for p in store.iterdir() if p.is_dir() and not p.name.startswith(".")):
            key = auth_info(read_json(d / "auth.json", {}))["key"]
            active = bool(key) and key == live_key
            accounts.append({
                "id": d.name,
                "uuid": key,
                "active": active,
                "auth": live_auth if active else str(d / "auth.json"),
                "usageCache": str(d / "usage.json"),
            })
    if not accounts:
        accounts.append({"id": "default", "uuid": live_key, "active": True, "auth": live_auth, "usageCache": None})
    return accounts


# --- rate limits ------------------------------------------------------------

def window_row(w):
    """One rate-limit window of the usage payload -> limit row (percent 0-100)."""
    if not isinstance(w, dict) or not isinstance(w.get("used_percent"), (int, float)):
        return None
    seconds = w.get("limit_window_seconds") or 0
    if seconds == 5 * 3600:
        kind, group = "session", "session"
    elif seconds == 7 * 86400:
        kind, group = "weekly_all", "weekly"
    else:
        kind, group = "window", "window"
    reset = w.get("reset_at")
    pct = float(w["used_percent"])
    return {
        "kind": kind,
        "group": group,
        "model": "",
        "percent": pct,
        "resetAt": datetime.datetime.fromtimestamp(reset, datetime.timezone.utc).isoformat() if isinstance(reset, (int, float)) else "",
        "severity": "critical" if pct >= 100 else "normal",
        "windowSeconds": int(seconds),
    }


def parse_limits(payload):
    """Usage payload (or account-codex's cached copy) -> limit rows, the 5-hour window first."""
    rl = (payload or {}).get("rate_limit") if isinstance(payload, dict) else None
    if not isinstance(rl, dict):
        return []
    rows = [window_row(rl.get("primary_window")), window_row(rl.get("secondary_window"))]
    return [r for r in rows if r]


def probe_decision(info, cache, state, now, min_interval, offline):
    """(should_fetch, status), as in claude-usage.py."""
    if not info["token"]:
        return False, "no-credentials"
    if state.get("rejected") == fingerprint(info["token"]):
        return False, "expired"
    if info["expiresAt"] and info["expiresAt"] <= now:
        return False, "expired"
    if now < (state.get("nextProbeAt") or 0):
        return False, state.get("status") or ""
    fetched = (cache or {}).get("fetched_at") or 0
    if now - fetched < min_interval or offline:
        return False, ""
    return True, ""


def fetch_usage(token, workspace, timeout=8):
    """(status code, body dict or None, retry-after header)"""
    headers = {"Authorization": f"Bearer {token}", "Accept": "application/json", "User-Agent": "codex-cli"}
    if workspace:
        headers["chatgpt-account-id"] = workspace
    try:
        with urllib.request.urlopen(urllib.request.Request(USAGE_URL, headers=headers), timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}"), ""
    except urllib.error.HTTPError as e:
        return e.code, None, e.headers.get("retry-after", "") if e.headers else ""
    except (OSError, ValueError):
        return 0, None, ""


def apply_response(code, body, retry_after, token, cache, state, now, min_interval):
    """Fold a usage response into (cache, state, status). The cache keeps account-codex's
    {fetched_at, rate_limit} shape and adds plan_type."""
    state = dict(state)
    if code == 200 and isinstance(body, dict) and parse_limits(body):
        cache = {"fetched_at": int(now), "rate_limit": body.get("rate_limit"), "plan_type": body.get("plan_type") or ""}
        state.pop("rejected", None)
        state.update(nextProbeAt=0, status="")
        return cache, state, ""
    if code in (401, 403):
        state.update(rejected=fingerprint(token), status="expired")
        return cache, state, "expired"
    if code == 429:
        state.update(nextProbeAt=now + max(min_interval, retry_after_seconds(retry_after, now)), status="rate-limited")
        return cache, state, "rate-limited"
    state.update(nextProbeAt=now + min_interval, status="")
    return cache, state, "unavailable"


def account_usage(account, args, states, now):
    info = auth_info(read_json(account["auth"], {}))
    cache_path = account["usageCache"] or str(pathlib.Path(args.cache_dir) / f"usage-{account['id']}.json")
    cache = read_json(cache_path, None)
    state = states.get(account["id"], {})
    should, status = probe_decision(info, cache, state, now, args.min_interval, args.offline)
    if should:
        code, body, retry_after = fetch_usage(info["token"], info["workspace"])
        new_cache, state, status = apply_response(code, body, retry_after, info["token"], cache, state, now, args.min_interval)
        if new_cache is not cache:
            cache = new_cache
            try:
                write_json_atomic(cache_path, cache)
            except OSError:
                pass
    return {
        "id": account["id"],
        "uuid": account["uuid"],
        "active": account["active"],
        "plan": info["plan"] or (cache or {}).get("plan_type") or "",
        "tier": "",
        "email": info["email"],
        "status": status,
        "fetchedAtMs": int(((cache or {}).get("fetched_at") or 0) * 1000),
        "limits": parse_limits(cache),
    }, state


# --- sessions ---------------------------------------------------------------

def usage_row(ts, model, usage, session, msg_id, owner):
    """Codex usage counts cached input inside input_tokens and reasoning inside output_tokens."""
    inp = int(usage.get("input_tokens") or 0)
    cached = int(usage.get("cached_input_tokens") or 0)
    written = int(usage.get("cache_write_input_tokens") or 0)
    return [ts, model or "unknown", max(0, inp - cached - written), int(usage.get("output_tokens") or 0), cached, written, session, msg_id, owner]


def session_rows(lines):
    """Rows of one Codex session file. The account is the session's creator. Files
    without token_usage_record lines (older Codex) fall back to the per-turn usage of
    token_count events, taken each time the running total changes."""
    owner = session = model = ""
    records = []
    fallback = []
    last_total = None
    for line in lines:
        if '"session_meta"' not in line and '"turn_context"' not in line and '"token_usage_record"' not in line and '"token_count"' not in line:
            continue
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        kind = rec.get("type")
        p = rec.get("payload") or {}
        if kind == "session_meta":
            owner = account_key(p.get("creator_user_id"), p.get("creator_account_id")) or owner
            session = str(p.get("id") or p.get("session_id") or session)
        elif kind == "turn_context":
            model = p.get("model") or model
        elif kind == "token_usage_record":
            ts = parse_timestamp(rec.get("timestamp"))
            if ts is not None and isinstance(p.get("usage"), dict):
                records.append(usage_row(ts, p.get("model") or model, p["usage"], str(p.get("session_id") or session), str(p.get("response_id") or ""), owner))
        elif kind == "event_msg" and p.get("type") == "token_count" and not records:
            info = p.get("info") or {}
            total = (info.get("total_token_usage") or {}).get("total_tokens")
            last = info.get("last_token_usage")
            ts = parse_timestamp(rec.get("timestamp"))
            if ts is not None and isinstance(last, dict) and total is not None and total != last_total:
                last_total = total
                fallback.append(usage_row(ts, model, last, session, f"tc:{session}:{total}", owner))
    return records or fallback


def dedupe_rows(rows):
    """One row per response id: a forked or resumed session can copy records of another."""
    seen = set()
    out = []
    for r in rows:
        if r[7]:
            if r[7] in seen:
                continue
            seen.add(r[7])
        out.append(r)
    return out


# --- who paid for a turn -----------------------------------------------------
#
# A session file names only the account that created it; a session resumed after an
# account switch keeps that name. account-codex logs every switch to live.jsonl in the
# store ({"at": epoch, "account": key}), and this helper adds a line when it sees the
# live login change some other way. Each row is billed to the account live at its
# time; rows before the first logged switch keep the session's creator.

def read_switches(store):
    out = []
    try:
        with open(pathlib.Path(store) / "live.jsonl", encoding="utf-8") as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if isinstance(e, dict) and isinstance(e.get("at"), (int, float)) and e.get("account"):
                    out.append((float(e["at"]), str(e["account"])))
    except OSError:
        pass
    return sorted(out)


def note_live(store, switches, live_key, now):
    """Log the live account when it is not the last one logged; returns the switches."""
    if not live_key or (switches and switches[-1][1] == live_key) or not pathlib.Path(store).is_dir():
        return switches
    try:
        with open(pathlib.Path(store) / "live.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps({"at": int(now), "account": live_key}) + "\n")
    except OSError:
        return switches
    return switches + [(float(int(now)), live_key)]


def bill_rows(rows, switches):
    """Rows with their account set to the one live at the row's time."""
    if not switches:
        return rows
    times = [t for t, _ in switches]
    out = []
    for r in rows:
        i = bisect.bisect_right(times, r[0]) - 1
        out.append(r if i < 0 else r[:8] + [switches[i][1]])
    return out


def home_rows(home, cache_dir, cache_name, since_epoch):
    rows = []
    for name in ("sessions", "archived_sessions"):
        d = pathlib.Path(home) / name
        if d.is_dir():
            rows += usage_common.collect_rows(d, pathlib.Path(cache_dir) / f"rows-{cache_name}{name}.json", since_epoch, session_rows)
    return rows


def collect_rows(codex_dir, cache_dir, since_epoch, homes_dir=None, switches=None):
    """Rows of the main Codex home, billed by the switch log, then of every per-account
    home under homes_dir, billed to the account whose login that home holds."""
    rows = bill_rows(home_rows(codex_dir, cache_dir, "", since_epoch), switches or [])
    homes = pathlib.Path(homes_dir) if homes_dir else None
    if homes and homes.is_dir():
        for home in sorted(p for p in homes.iterdir() if p.is_dir()):
            if home.resolve() == pathlib.Path(codex_dir).resolve():
                continue
            key = auth_info(read_json(home / "auth.json", {}))["key"]
            extra = home_rows(home, cache_dir, f"home-{home.name}-", since_epoch)
            rows += [r[:8] + [key] for r in extra] if key else extra
    # Main home first: a record copied into another home keeps the account it ran on
    return dedupe_rows(rows)


def load_prices(cache_path, today, offline):
    return usage_common.load_prices(cache_path, today, offline, CODEX_MODELS)


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    cache_dir = pathlib.Path(args.cache_dir)
    now = time.time()
    today = datetime.date.today()

    accounts = discover_accounts(args.store, args.codex_dir)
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
    live_key = auth_info(read_json(pathlib.Path(args.codex_dir) / "auth.json", {}))["key"]
    switches = note_live(args.store, read_switches(args.store), live_key, now)
    rows = collect_rows(args.codex_dir, cache_dir, since, args.homes, switches)
    prices = load_prices(cache_dir / "prices.json", today.isoformat(), args.offline)
    report = build_report(report_accounts, aggregate(rows, today, prices), today, bool(prices))
    record_report(args.db, "codex", rows, report_accounts, today, prices)
    json.dump(report, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
