"""Shared parts of the model usage helpers (claude-usage.py, codex-usage.py).

Rows are the unit both helpers count tokens in:
  [epoch_s, model, input, output, cache_read, cache_write, session, message_id, account]
where input excludes cached input, account is the account key the row belongs to
("" when unknown) and message_id dedupes repeated copies of one response.

Spending history: record_daily() keeps one row per day, provider, account and model in
a SQLite database (~/.local/share/frostalia/usage.sqlite by default), so it outlives the
transcripts and can be graphed later. See SCHEMA.
"""

import datetime
import hashlib
import json
import os
import pathlib
import re
import sqlite3
import time
import urllib.request

LITELLM_URL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
ROWS_CACHE_VERSION = 1
HOME = pathlib.Path.home()
DEFAULT_DB = os.environ.get("FROSTALIA_USAGE_DB", str(HOME / ".local/share/frostalia/usage.sqlite"))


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


def retry_after_seconds(value, now):
    value = (value or "").strip()
    if value.isdigit():
        return int(value)
    try:
        from email.utils import parsedate_to_datetime
        return max(0, int(parsedate_to_datetime(value).timestamp() - now))
    except (TypeError, ValueError):
        return 0


def parse_timestamp(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        return int(datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp())
    except ValueError:
        return None


# --- transcripts ------------------------------------------------------------

def collect_rows(root_dir, cache_path, since_epoch, parse):
    """Rows of every *.jsonl under root_dir modified since `since_epoch`, re-reading only
    changed files. `parse` turns an open file into that file's rows."""
    cache = read_json(cache_path, {}) or {}
    files = cache.get("files") if cache.get("version") == ROWS_CACHE_VERSION else None
    files = files or {}
    fresh = {}
    rows = []
    changed = False
    for path in pathlib.Path(root_dir).rglob("*.jsonl"):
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
                    entry = {"stamp": stamp, "rows": parse(f)}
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


# --- prices -----------------------------------------------------------------

def load_prices(cache_path, today, offline, pattern):
    """{model: [input, output, cache_read, cache_write] USD per token} for the LiteLLM
    models whose name fully matches `pattern`, refreshed daily."""
    cache = read_json(cache_path, None)
    if cache and (cache.get("updated") == today or offline):
        return cache.get("models") or {}
    if offline:
        return {}
    try:
        with urllib.request.urlopen(urllib.request.Request(LITELLM_URL, headers={"User-Agent": "frostalia-shell"}), timeout=10) as r:
            models = extract_prices(json.loads(r.read()), pattern)
        if models:
            write_json_atomic(cache_path, {"updated": today, "models": models})
            return models
    except (OSError, ValueError):
        pass
    return (cache or {}).get("models") or {}


def extract_prices(table, pattern):
    models = {}
    for key, v in (table or {}).items():
        if not re.fullmatch(pattern, key) or not isinstance(v, dict):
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
    """Prices of the model itself, else (Claude only) of the newest priced model of its family."""
    key = model_key(model)
    if key in prices:
        return prices[key]
    family = model_family(model)
    if not family:
        return None
    same = [k for k in prices if model_family(k) == family and not re.search(r"\d{8}$", k)]
    return prices[max(same, key=version_tuple)] if same else None


def row_cost(r, prices):
    p = price_for(r[1], prices)
    return (r[2] * p[0] + r[3] * p[1] + r[4] * p[2] + r[5] * p[3]) if p else 0.0


# --- aggregation ------------------------------------------------------------

def week_dates(today):
    monday = today - datetime.timedelta(days=today.weekday())
    return [monday + datetime.timedelta(days=i) for i in range(7)]


def window_start(today):
    """First day the helpers count: the Monday of this week or the 1st, whichever is earlier."""
    return min(week_dates(today)[0], today.replace(day=1))


def empty_totals():
    return {"today": 0, "week": 0, "month": 0, "todayCost": 0.0, "weekCost": 0.0, "monthCost": 0.0, "daily": [0] * 7, "dailyCost": [0.0] * 7, "models": {}, "weekSessions": 0}


def aggregate(rows, today, prices, tz=None):
    """Totals per account key ("" = not attributed) over the calendar week and month."""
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
        cost = row_cost(r, prices)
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


def build_report(accounts, totals_by_key, today, priced):
    """Report of the helpers. Accounts carry their row key as "uuid"."""
    known = {a["uuid"] for a in accounts if a["uuid"]}
    if len(accounts) == 1:
        # One account: every row is its own, attributed or not
        accounts[0]["tokens"] = merge_totals(totals_by_key.values())
        other = empty_totals()
    else:
        for a in accounts:
            a["tokens"] = totals_by_key.get(a["uuid"], empty_totals()) if a["uuid"] else empty_totals()
        other = merge_totals(t for u, t in totals_by_key.items() if u not in known)
    return {
        "generatedAtMs": int(time.time() * 1000),
        "weekStart": week_dates(today)[0].isoformat(),
        "today": today.isoformat(),
        "priced": priced,
        "accounts": accounts,
        "unattributed": other,
        "total": merge_totals(totals_by_key.values()),
    }


# --- spending history (SQLite) ------------------------------------------------

SCHEMA = """
CREATE TABLE IF NOT EXISTS daily_usage (
  day                TEXT NOT NULL,     -- local date, YYYY-MM-DD
  provider           TEXT NOT NULL,     -- "claude", "codex"
  account            TEXT NOT NULL,     -- account key (Claude uuid, Codex user:workspace); "" = unknown
  account_name       TEXT NOT NULL,     -- saved profile name when known
  model              TEXT NOT NULL,
  input_tokens       INTEGER NOT NULL,  -- uncached input
  output_tokens      INTEGER NOT NULL,
  cache_read_tokens  INTEGER NOT NULL,
  cache_write_tokens INTEGER NOT NULL,
  total_tokens       INTEGER NOT NULL,
  cost_usd           REAL NOT NULL,     -- API-price estimate (LiteLLM), 0 when unpriced
  updated_at         INTEGER NOT NULL,  -- epoch seconds
  PRIMARY KEY (day, provider, account, model)
);
"""


def daily_rows(rows, since, today, prices, tz=None):
    """{(day, account, model): [input, output, cache_read, cache_write, total, cost]} for
    the days from `since` to `today`."""
    out = {}
    for r in rows:
        day = datetime.datetime.fromtimestamp(r[0], tz).date()
        if day < since or day > today:
            continue
        tokens = r[2] + r[3] + r[4] + r[5]
        if tokens <= 0:
            continue
        v = out.setdefault((day.isoformat(), r[8], model_key(r[1])), [0, 0, 0, 0, 0, 0.0])
        for i in range(4):
            v[i] += r[2 + i]
        v[4] += tokens
        v[5] += row_cost(r, prices)
    return out


def record_daily(db_path, provider, daily, names, now=None):
    """Upserts daily_rows() output. A day only ever grows (transcripts are append-only), so
    each column keeps the larger of the stored and the new value: transcripts that were
    cleaned up since, or a run without prices, never shrink what is already recorded."""
    if not daily:
        return
    now = int(now or time.time())
    pathlib.Path(db_path).parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(db_path, timeout=10)
    try:
        con.executescript(SCHEMA)
        con.executemany(
            """INSERT INTO daily_usage VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
               ON CONFLICT (day, provider, account, model) DO UPDATE SET
                 account_name = CASE WHEN excluded.account_name != '' THEN excluded.account_name ELSE account_name END,
                 input_tokens = max(input_tokens, excluded.input_tokens),
                 output_tokens = max(output_tokens, excluded.output_tokens),
                 cache_read_tokens = max(cache_read_tokens, excluded.cache_read_tokens),
                 cache_write_tokens = max(cache_write_tokens, excluded.cache_write_tokens),
                 total_tokens = max(total_tokens, excluded.total_tokens),
                 cost_usd = max(cost_usd, excluded.cost_usd),
                 updated_at = CASE WHEN excluded.total_tokens > total_tokens OR excluded.cost_usd > cost_usd
                                   THEN excluded.updated_at ELSE updated_at END""",
            [(day, provider, account, names.get(account, ""), model, *v[:5], round(v[5], 6), now)
             for (day, account, model), v in sorted(daily.items())],
        )
        con.commit()
    finally:
        con.close()


def record_report(db_path, provider, rows, accounts, today, prices, tz=None):
    """Writes the counted window of `rows` to the spending history. With a single account
    every row is its own, like in build_report."""
    try:
        if len(accounts) == 1 and accounts[0]["uuid"]:
            only = accounts[0]["uuid"]
            rows = [r if r[8] else r[:8] + [only] for r in rows]
        names = {a["uuid"]: a["id"] for a in accounts if a["uuid"]}
        record_daily(db_path, provider, daily_rows(rows, window_start(today), today, prices, tz), names)
    except (OSError, sqlite3.Error) as e:
        # History is a nice-to-have: never lose the report over it
        import sys
        print(f"usage history not recorded: {e}", file=sys.stderr)
