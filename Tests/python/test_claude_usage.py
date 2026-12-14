"""Claude usage helper: accounts, rate-limit caching, transcript counting and the shell's wiring."""
import datetime
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import time
import unittest
from contextlib import redirect_stdout

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts/python/src/model-usage/claude-usage.py"

spec = importlib.util.spec_from_file_location("claude_usage", SCRIPT)
cu = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cu)

PAYLOAD = {
    "five_hour": {"utilization": 63.0, "utilization_precise": 62.4, "resets_at": "2026-12-12T14:40:00+00:00"},
    "seven_day": {"utilization": 36.0, "resets_at": "2026-12-17T23:00:00+00:00"},
    "limits": [
        {"kind": "session", "group": "session", "percent": 63, "percent_precise": 62.4, "severity": "normal", "resets_at": "2026-12-12T14:40:00+00:00", "scope": None},
        {"kind": "weekly_all", "group": "weekly", "percent": 36, "severity": "high", "resets_at": "2026-12-17T23:00:00+00:00", "scope": None},
        {"kind": "weekly_scoped", "group": "weekly", "percent": 80, "resets_at": "x", "scope": {"model": {"display_name": "Fable"}}},
    ],
}


def assistant(ts, msg_id, session, out=10, inp=1, cr=100, cw=5, model="claude-opus-5-5"):
    return json.dumps({
        "type": "assistant",
        "timestamp": ts,
        "sessionId": session,
        "message": {"id": msg_id, "model": model, "usage": {"input_tokens": inp, "output_tokens": out, "cache_read_input_tokens": cr, "cache_creation_input_tokens": cw}},
    })


def owner(uuid, session):
    return json.dumps({"type": "session-owner", "accountUuid": uuid, "sessionId": session})


def local_ts(day, hour=12):
    """ISO timestamp (UTC) of a local date and hour, like Claude Code writes."""
    return datetime.datetime.combine(day, datetime.time(hour)).astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z")


class LimitTests(unittest.TestCase):
    def test_limits_list(self):
        rows = cu.parse_limits(PAYLOAD)
        self.assertEqual([r["kind"] for r in rows], ["session", "weekly_all", "weekly_scoped"])
        self.assertEqual(rows[0]["percent"], 62.4)
        self.assertEqual(rows[1]["severity"], "high")
        self.assertEqual(rows[2]["model"], "Fable")
        self.assertEqual(rows[2]["severity"], "normal")

    def test_legacy_cache(self):
        # account-claude list writes only five_hour / seven_day
        rows = cu.parse_limits({"fetched_at": 1, "five_hour": PAYLOAD["five_hour"], "seven_day": PAYLOAD["seven_day"]})
        self.assertEqual([(r["kind"], r["group"], r["percent"]) for r in rows], [("session", "session", 62.4), ("weekly_all", "weekly", 36.0)])

    def test_null_windows(self):
        self.assertEqual(cu.parse_limits({"five_hour": None, "seven_day": None}), [])
        self.assertEqual(cu.parse_limits(None), [])
        self.assertEqual(cu.parse_limits({"limits": [{"kind": "session"}]}), [])

    def test_retry_after(self):
        self.assertEqual(cu.retry_after_seconds("120", 0), 120)
        self.assertEqual(cu.retry_after_seconds("", 0), 0)
        self.assertEqual(cu.retry_after_seconds("Thu, 01 Jan 1970 00:10:00 GMT", 0), 600)


class ProbeTests(unittest.TestCase):
    NOW = 1_800_000_000

    def creds(self, token="tok", expires_in=3600):
        return {"claudeAiOauth": {"accessToken": token, "expiresAt": (self.NOW + expires_in) * 1000, "subscriptionType": "pro"}}

    def decide(self, creds, cache=None, state=None, offline=False):
        return cu.probe_decision({}, creds, cache, state or {}, self.NOW, 300, offline)

    def test_fetches_without_cache(self):
        self.assertEqual(self.decide(self.creds()), (True, ""))

    def test_fresh_cache_is_reused(self):
        self.assertEqual(self.decide(self.creds(), {"fetched_at": self.NOW - 100}), (False, ""))
        self.assertEqual(self.decide(self.creds(), {"fetched_at": self.NOW - 400}), (True, ""))

    def test_offline(self):
        self.assertEqual(self.decide(self.creds(), offline=True), (False, ""))

    def test_expired_token_is_not_used(self):
        # Inactive accounts keep their stored token, which is never refreshed here
        self.assertEqual(self.decide(self.creds(expires_in=-10)), (False, "expired"))

    def test_no_credentials(self):
        self.assertEqual(self.decide({}), (False, "no-credentials"))

    def test_rejected_token_is_not_retried(self):
        state = {"rejected": cu.fingerprint("tok")}
        self.assertEqual(self.decide(self.creds(), state=state), (False, "expired"))
        # A new token (refreshed by Claude Code) is tried again
        self.assertEqual(self.decide(self.creds(token="new"), state=state), (True, ""))

    def test_backoff(self):
        state = {"nextProbeAt": self.NOW + 60, "status": "rate-limited"}
        self.assertEqual(self.decide(self.creds(), state=state), (False, "rate-limited"))

    def test_success_keeps_claude_account_shape(self):
        cache, state, status = cu.apply_response(200, PAYLOAD, "", "tok", None, {"rejected": "x"}, self.NOW, 300)
        self.assertEqual(status, "")
        self.assertEqual(cache["fetched_at"], self.NOW)
        self.assertEqual(cache["seven_day"], PAYLOAD["seven_day"])
        self.assertEqual(cache["limits"], PAYLOAD["limits"])
        self.assertNotIn("rejected", state)

    def test_rejection(self):
        old = {"fetched_at": 1}
        cache, state, status = cu.apply_response(401, None, "", "tok", old, {}, self.NOW, 300)
        self.assertIs(cache, old)
        self.assertEqual((status, state["rejected"]), ("expired", cu.fingerprint("tok")))

    def test_rate_limited(self):
        _, state, status = cu.apply_response(429, None, "900", "tok", None, {}, self.NOW, 300)
        self.assertEqual(status, "rate-limited")
        self.assertEqual(state["nextProbeAt"], self.NOW + 900)
        _, state, _ = cu.apply_response(429, None, "5", "tok", None, {}, self.NOW, 300)
        self.assertEqual(state["nextProbeAt"], self.NOW + 300)

    def test_network_error(self):
        _, state, status = cu.apply_response(0, None, "", "tok", None, {}, self.NOW, 300)
        self.assertEqual(status, "unavailable")
        self.assertEqual(state["nextProbeAt"], self.NOW + 300)
        # A 200 with an error body is not a usage payload
        _, _, status = cu.apply_response(200, {"error": "x"}, "", "tok", None, {}, self.NOW, 300)
        self.assertEqual(status, "unavailable")


class AccountTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.store = self.root / "store"
        self.claude_dir = self.root / ".claude"
        self.claude_dir.mkdir()
        self.claude_json = self.root / ".claude.json"

    def tearDown(self):
        self.tmp.cleanup()

    def profile(self, name, uuid):
        d = self.store / name
        d.mkdir(parents=True)
        (d / "oauthAccount.json").write_text(json.dumps({"accountUuid": uuid}))
        (d / "credentials.json").write_text("{}")

    def test_profiles_from_store(self):
        self.profile("work", "u2")
        self.profile("home", "u1")
        self.claude_json.write_text(json.dumps({"oauthAccount": {"accountUuid": "u2"}}))
        accounts = cu.discover_accounts(self.store, self.claude_dir, self.claude_json)
        self.assertEqual([a["id"] for a in accounts], ["home", "work"])
        self.assertEqual([a["active"] for a in accounts], [False, True])
        # The active account reads the live credentials, the others their stored copy
        self.assertEqual(accounts[1]["credentials"], str(self.claude_dir / ".credentials.json"))
        self.assertEqual(accounts[0]["credentials"], str(self.store / "home/credentials.json"))
        self.assertEqual(accounts[0]["usageCache"], str(self.store / "home/usage.json"))

    def test_no_store_uses_live_login(self):
        self.claude_json.write_text(json.dumps({"oauthAccount": {"accountUuid": "u1"}}))
        accounts = cu.discover_accounts(self.store, self.claude_dir, self.claude_json)
        self.assertEqual(len(accounts), 1)
        self.assertEqual((accounts[0]["id"], accounts[0]["uuid"], accounts[0]["active"], accounts[0]["usageCache"]), ("default", "u1", True, None))

    def test_unsaved_live_login_is_not_active(self):
        self.profile("home", "u1")
        self.claude_json.write_text(json.dumps({"oauthAccount": {"accountUuid": "other"}}))
        accounts = cu.discover_accounts(self.store, self.claude_dir, self.claude_json)
        self.assertFalse(accounts[0]["active"])


class TranscriptTests(unittest.TestCase):
    def test_rows_take_the_owner_above(self):
        lines = [
            assistant("2026-12-10T10:00:00Z", "m0", "s1"),
            owner("u1", "s1"),
            assistant("2026-12-10T10:01:00Z", "m1", "s1"),
            json.dumps({"type": "user", "message": {"content": "assistant usage"}}),
            owner("u2", "s1"),
            assistant("2026-12-10T10:02:00Z", "m2", "s1"),
            "{broken",
        ]
        rows = cu.transcript_rows(lines)
        self.assertEqual([r[7] for r in rows], ["m0", "m1", "m2"])
        self.assertEqual([r[8] for r in rows], ["", "u1", "u2"])
        self.assertEqual(rows[1][2:6], [1, 10, 100, 5])

    def test_dedupe_keeps_largest_output(self):
        rows = [
            [0, "m", 1, 5, 0, 0, "s1", "id1", "u1"],
            [0, "m", 1, 9, 0, 0, "s1", "id1", "u1"],
            [0, "m", 1, 7, 0, 0, "s1", "id1", "u1"],
            [0, "m", 1, 1, 0, 0, "s1", "", "u1"],
            [0, "m", 1, 1, 0, 0, "s1", "", "u1"],
        ]
        out = cu.dedupe_rows(rows)
        self.assertEqual(sorted(r[3] for r in out), [1, 1, 9])

    def test_dedupe_gives_unowned_rows_their_session_owner(self):
        # Subagent transcripts have no session-owner of their own
        rows = [[0, "m", 1, 1, 0, 0, "s1", "a", "u1"], [0, "m", 1, 1, 0, 0, "s1", "b", ""], [0, "m", 1, 1, 0, 0, "s2", "c", ""]]
        owners = {r[7]: r[8] for r in cu.dedupe_rows(rows)}
        self.assertEqual(owners, {"a": "u1", "b": "u1", "c": ""})

    def test_collect_rows_rereads_only_changed_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = pathlib.Path(tmp) / "projects/p"
            projects.mkdir(parents=True)
            cache = pathlib.Path(tmp) / "rows.json"
            a = projects / "a.jsonl"
            b = projects / "sub/b.jsonl"
            b.parent.mkdir()
            a.write_text(assistant("2026-12-10T10:00:00Z", "m1", "s") + "\n")
            b.write_text(assistant("2026-12-10T10:00:00Z", "m2", "s") + "\n")
            rows = cu.collect_rows(projects.parent, cache, 0)
            self.assertEqual(sorted(r[7] for r in rows), ["m1", "m2"])
            # Poison the cached rows of a: an unchanged file is not re-read
            data = json.loads(cache.read_text())
            data["files"][str(a)]["rows"][0][7] = "cached"
            cache.write_text(json.dumps(data))
            self.assertEqual(sorted(r[7] for r in cu.collect_rows(projects.parent, cache, 0)), ["cached", "m2"])
            # A changed file is
            a.write_text(assistant("2026-12-10T10:00:00Z", "m3", "s") + "\n" + assistant("2026-12-10T10:00:00Z", "m4", "s") + "\n")
            self.assertEqual(sorted(r[7] for r in cu.collect_rows(projects.parent, cache, 0)), ["m2", "m3", "m4"])
            # Files older than the cutoff are skipped and dropped from the cache
            os.utime(b, (1000, 1000))
            self.assertEqual(sorted(r[7] for r in cu.collect_rows(projects.parent, cache, 10_000)), ["m3", "m4"])
            self.assertNotIn(str(b), json.loads(cache.read_text())["files"])


class PriceTests(unittest.TestCase):
    PRICES = {"claude-opus-5-5": [1, 2, 3, 4], "claude-opus-5": [9, 9, 9, 9], "claude-opus-4-5-20251101": [7, 7, 7, 7], "claude-haiku-4-5": [5, 5, 5, 5]}

    def test_exact_model(self):
        self.assertEqual(cu.price_for("claude-opus-5-5", self.PRICES), [1, 2, 3, 4])
        self.assertEqual(cu.price_for("claude-haiku-4-5-20251001", self.PRICES), [5, 5, 5, 5])

    def test_newest_of_family(self):
        self.assertEqual(cu.price_for("claude-opus-6-1", self.PRICES), [1, 2, 3, 4])
        self.assertIsNone(cu.price_for("claude-sonnet-5", self.PRICES))
        self.assertIsNone(cu.price_for("<synthetic>", self.PRICES))

    def test_extract(self):
        table = {
            "claude-opus-5-5": {"input_cost_per_token": 1e-6, "output_cost_per_token": 5e-6, "cache_read_input_token_cost": 1e-7, "cache_creation_input_token_cost": 2e-6},
            "anthropic/claude-opus-5-5": {"input_cost_per_token": 1},
            "claude-free": {"input_cost_per_token": 0},
            "gpt-5": {"input_cost_per_token": 1},
        }
        self.assertEqual(cu.extract_prices(table), {"claude-opus-5-5": [1e-6, 5e-6, 1e-7, 2e-6]})


class AggregateTests(unittest.TestCase):
    TODAY = datetime.date(2026, 12, 11)  # a Friday; the week started Monday 7th

    def row(self, day, tokens, uuid, session="s", model="claude-opus-5-5"):
        ts = int(datetime.datetime.combine(day, datetime.time(12)).timestamp())
        return [ts, model, tokens, 0, 0, 0, session, f"{day}-{tokens}-{uuid}", uuid]

    def test_periods(self):
        d = datetime.date
        rows = [
            self.row(self.TODAY, 100, "u1"),
            self.row(d(2026, 12, 8), 50, "u1", session="s2"),
            self.row(d(2026, 12, 2), 7, "u1"),  # this month, last week
            self.row(d(2026, 11, 30), 1000, "u1"),  # last month, but not this week
            self.row(d(2026, 12, 12), 9, "u1"),  # tomorrow (clock skew)
            self.row(self.TODAY, 30, "u2"),
        ]
        out = cu.aggregate(rows, self.TODAY, {"claude-opus-5-5": [0.01, 0, 0, 0]})
        u1 = out["u1"]
        self.assertEqual((u1["today"], u1["week"], u1["month"]), (100, 150, 157))
        self.assertEqual(u1["daily"], [0, 50, 0, 0, 100, 0, 0])
        self.assertAlmostEqual(u1["todayCost"], 1.0)
        self.assertAlmostEqual(u1["monthCost"], 1.57)
        self.assertEqual(u1["weekSessions"], 2)
        self.assertEqual(u1["models"], {"claude-opus-5-5": 150})
        self.assertEqual(out["u2"]["today"], 30)

    def test_week_spanning_months(self):
        # Week of Mon Nov 30: rows from Nov 30 count for the week but not the month
        today = datetime.date(2026, 12, 2)
        out = cu.aggregate([self.row(datetime.date(2026, 11, 30), 10, "u")], today, {})
        self.assertEqual((out["u"]["week"], out["u"]["month"], out["u"]["daily"][0]), (10, 0, 10))

    def test_zero_token_rows_are_skipped(self):
        out = cu.aggregate([self.row(self.TODAY, 0, "u", model="<synthetic>")], self.TODAY, {})
        self.assertEqual(out, {})

    def test_report_splits_accounts(self):
        totals = cu.aggregate([self.row(self.TODAY, 100, "u1"), self.row(self.TODAY, 30, "u2"), self.row(self.TODAY, 5, ""), self.row(self.TODAY, 1, "gone")], self.TODAY, {})
        accounts = [{"id": "a", "uuid": "u1"}, {"id": "b", "uuid": "u2"}, {"id": "c", "uuid": ""}]
        r = cu.build_report(accounts, totals, self.TODAY, False)
        self.assertEqual([a["tokens"]["today"] for a in r["accounts"]], [100, 30, 0])
        self.assertEqual(r["unattributed"]["today"], 6)
        self.assertEqual(r["total"]["today"], 136)
        self.assertEqual((r["weekStart"], r["today"], r["priced"]), ("2026-12-07", "2026-12-11", False))

    def test_report_single_account_owns_everything(self):
        totals = cu.aggregate([self.row(self.TODAY, 100, "u1"), self.row(self.TODAY, 5, "")], self.TODAY, {})
        r = cu.build_report([{"id": "default", "uuid": "u1"}], totals, self.TODAY, True)
        self.assertEqual(r["accounts"][0]["tokens"]["today"], 105)
        self.assertEqual(r["unattributed"]["today"], 0)


class EndToEndTests(unittest.TestCase):
    def test_offline_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            store, claude_dir, cache_dir = root / "store", root / ".claude", root / "cache"
            today = datetime.date.today()
            for name, uuid in (("home", "u1"), ("work", "u2")):
                (store / name).mkdir(parents=True)
                (store / name / "oauthAccount.json").write_text(json.dumps({"accountUuid": uuid}))
                (store / name / "credentials.json").write_text(json.dumps({"claudeAiOauth": {"accessToken": "t", "expiresAt": 0, "subscriptionType": "max", "rateLimitTier": "default_claude_max_5x"}}))
            (store / "home/usage.json").write_text(json.dumps({"fetched_at": int(time.time()) - 3600, "five_hour": PAYLOAD["five_hour"], "seven_day": PAYLOAD["seven_day"]}))
            (claude_dir / "projects/p").mkdir(parents=True)
            (claude_dir / ".credentials.json").write_text(json.dumps({"claudeAiOauth": {"accessToken": "live", "subscriptionType": "pro"}}))
            (root / ".claude.json").write_text(json.dumps({"oauthAccount": {"accountUuid": "u2"}}))
            (claude_dir / "projects/p/s.jsonl").write_text("\n".join([
                owner("u1", "s1"), assistant(local_ts(today), "m1", "s1", out=10, inp=0, cr=0, cw=0),
                owner("u2", "s2"), assistant(local_ts(today), "m2", "s2", out=3, inp=0, cr=0, cw=0),
            ]) + "\n")
            out = io.StringIO()
            with redirect_stdout(out):
                cu.main(["--store", str(store), "--claude-dir", str(claude_dir), "--claude-json", str(root / ".claude.json"), "--cache-dir", str(cache_dir), "--offline", "--db", str(root / "usage.sqlite")])
            r = json.loads(out.getvalue())
            home, work = r["accounts"]
            self.assertEqual((home["id"], home["active"], work["active"]), ("home", False, True))
            self.assertEqual((home["plan"], home["tier"]), ("max", "default_claude_max_5x"))
            self.assertEqual(work["plan"], "pro")  # live credentials for the active account
            self.assertEqual([l["kind"] for l in home["limits"]], ["session", "weekly_all"])
            self.assertEqual(work["limits"], [])
            self.assertEqual((home["tokens"]["today"], work["tokens"]["today"]), (10, 3))
            self.assertFalse(r["priced"])
            self.assertTrue((cache_dir / "rows.json").exists())


class ShellWiringTests(unittest.TestCase):
    def test_provider_runs_the_helper(self):
        qml = (ROOT / "Services/System/ModelUsage/ClaudeProvider.qml").read_text()
        self.assertIn('"/Scripts/python/src/model-usage/claude-usage.py"', qml)
        self.assertIn("--cache-dir", qml)
        self.assertTrue(SCRIPT.exists())

    def test_cache_files_are_private(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "store/a/usage.json"
            cu.write_json_atomic(path, {"x": 1})
            self.assertEqual(json.loads(path.read_text()), {"x": 1})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
