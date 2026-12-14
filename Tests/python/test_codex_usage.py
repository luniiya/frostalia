"""Codex usage helper and the shared spending history: accounts, limits, session counting, SQLite."""
import base64
import datetime
import importlib.util
import io
import json
import pathlib
import sqlite3
import sys
import tempfile
import time
import unittest
import unittest.mock
from contextlib import redirect_stdout

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts/python/src/model-usage/codex-usage.py"

spec = importlib.util.spec_from_file_location("codex_usage", SCRIPT)
xu = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xu)
common = sys.modules["usage_common"]


def jwt(claims):
    body = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    return f"h.{body}.s"


def auth(user, workspace, email="a@example.com", plan="plus", exp=None, token="tok"):
    access = jwt({"exp": exp or int(time.time()) + 86400, "n": token})
    return {
        "auth_mode": "chatgpt",
        "OPENAI_API_KEY": None,
        "tokens": {
            "id_token": jwt({"email": email, "https://api.openai.com/auth": {"chatgpt_user_id": user, "chatgpt_account_id": workspace, "chatgpt_plan_type": plan}}),
            "access_token": access,
            "refresh_token": "r",
            "account_id": workspace,
        },
    }


PAYLOAD = {
    "plan_type": "plus",
    "rate_limit": {
        "primary_window": {"used_percent": 93, "limit_window_seconds": 18000, "reset_after_seconds": 100, "reset_at": 1797284893},
        "secondary_window": {"used_percent": 14, "limit_window_seconds": 604800, "reset_at": 1797848555},
    },
}


def line(kind, payload, ts="2026-12-14T10:00:00Z"):
    return json.dumps({"timestamp": ts, "type": kind, "payload": payload})


def record(resp, inp=100, cached=60, out=10, model="gpt-6.3-astra", ts="2026-12-14T10:00:00Z", session="s1"):
    return line("token_usage_record", {"session_id": session, "response_id": resp, "model": model,
                                       "usage": {"input_tokens": inp, "cached_input_tokens": cached, "cache_write_input_tokens": 0, "output_tokens": out}}, ts)


def meta(user="u1", workspace="w1", session="s1"):
    return line("session_meta", {"id": session, "creator_user_id": user, "creator_account_id": workspace})


class AccountTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.store, self.codex = root / "store", root / "codex"
        for name, user in (("home", "u1"), ("work", "u2")):
            (self.store / name).mkdir(parents=True)
            (self.store / name / "auth.json").write_text(json.dumps(auth(user, "w1", plan="pro" if name == "work" else "plus")))
        self.codex.mkdir()
        (self.codex / "auth.json").write_text(json.dumps(auth("u2", "w1")))

    def tearDown(self):
        self.tmp.cleanup()

    def test_profiles_matched_by_token_identity(self):
        home, work = xu.discover_accounts(self.store, self.codex)
        self.assertEqual((home["id"], home["uuid"], home["active"]), ("home", "chatgpt:u1:w1", False))
        self.assertEqual((work["active"], work["auth"]), (True, str(self.codex / "auth.json")))
        self.assertEqual(home["auth"], str(self.store / "home/auth.json"))

    def test_no_store_uses_live_login(self):
        (only,) = xu.discover_accounts(self.store / "missing", self.codex)
        self.assertEqual((only["id"], only["uuid"], only["active"], only["usageCache"]), ("default", "chatgpt:u2:w1", True, None))

    def test_auth_info(self):
        info = xu.auth_info(auth("u1", "w9", email="x@y", plan="pro", exp=123))
        self.assertEqual((info["workspace"], info["plan"], info["email"], info["expiresAt"], info["key"]), ("w9", "pro", "x@y", 123, "chatgpt:u1:w9"))
        self.assertEqual(xu.auth_info({})["key"], "")
        self.assertEqual(xu.jwt_claims("not a jwt"), {})


class LimitTests(unittest.TestCase):
    def test_windows(self):
        session, week = xu.parse_limits(PAYLOAD)
        self.assertEqual((session["kind"], session["percent"], session["windowSeconds"]), ("session", 93.0, 18000))
        self.assertEqual(session["resetAt"], datetime.datetime.fromtimestamp(1797284893, datetime.timezone.utc).isoformat())
        self.assertEqual((week["kind"], week["group"]), ("weekly_all", "weekly"))

    def test_other_window_and_full(self):
        (row,) = xu.parse_limits({"rate_limit": {"primary_window": {"used_percent": 100, "limit_window_seconds": 3600}}})
        self.assertEqual((row["kind"], row["severity"], row["resetAt"]), ("window", "critical", ""))

    def test_missing(self):
        self.assertEqual(xu.parse_limits(None), [])
        self.assertEqual(xu.parse_limits({"rate_limit": {"primary_window": None, "secondary_window": {}}}), [])

    def test_probe(self):
        info = xu.auth_info(auth("u1", "w1"))
        now = time.time()
        self.assertEqual(xu.probe_decision(info, None, {}, now, 120, False), (True, ""))
        self.assertEqual(xu.probe_decision(info, {"fetched_at": now - 10}, {}, now, 120, False), (False, ""))
        self.assertEqual(xu.probe_decision(info, None, {}, now, 120, True), (False, ""))
        expired = xu.auth_info(auth("u1", "w1", exp=int(now) - 1))
        self.assertEqual(xu.probe_decision(expired, None, {}, now, 120, False), (False, "expired"))
        self.assertEqual(xu.probe_decision(xu.auth_info({}), None, {}, now, 120, False), (False, "no-credentials"))
        rejected = {"rejected": common.fingerprint(info["token"])}
        self.assertEqual(xu.probe_decision(info, None, rejected, now, 120, False), (False, "expired"))

    def test_responses(self):
        now = 1000.0
        cache, state, status = xu.apply_response(200, PAYLOAD, "", "t", None, {"rejected": "x"}, now, 120)
        self.assertEqual((status, cache["fetched_at"], cache["plan_type"]), ("", 1000, "plus"))
        self.assertEqual(cache["rate_limit"], PAYLOAD["rate_limit"])  # account-codex's shape
        self.assertNotIn("rejected", state)
        old = {"fetched_at": 5}
        cache, state, status = xu.apply_response(401, None, "", "t", old, {}, now, 120)
        self.assertEqual((cache, status, state["rejected"]), (old, "expired", common.fingerprint("t")))
        cache, state, status = xu.apply_response(429, None, "600", "t", old, {}, now, 120)
        self.assertEqual((status, state["nextProbeAt"]), ("rate-limited", 1600))
        self.assertEqual(xu.apply_response(0, None, "", "t", old, {}, now, 120)[2], "unavailable")


class SessionTests(unittest.TestCase):
    def test_records_belong_to_the_session_creator(self):
        rows = xu.session_rows([meta(), line("turn_context", {"model": "gpt-6.2-astra"}), record("r1"), record("r2", model=None)])
        self.assertEqual(len(rows), 2)
        ts, model, inp, out, cached, written, session, msg, owner = rows[0]
        self.assertEqual((model, inp, out, cached, written, session, msg, owner), ("gpt-6.3-astra", 40, 10, 60, 0, "s1", "r1", "chatgpt:u1:w1"))
        self.assertEqual(rows[1][1], "gpt-6.2-astra")  # falls back to the turn's model

    def test_token_count_fallback(self):
        def tc(total, last):
            return line("event_msg", {"type": "token_count", "info": {"total_token_usage": {"total_tokens": total}, "last_token_usage": {"input_tokens": last, "output_tokens": 1}}})
        rows = xu.session_rows([meta(), line("turn_context", {"model": "gpt-5"}), tc(10, 9), tc(10, 9), tc(25, 14)])
        self.assertEqual([(r[1], r[2], r[8]) for r in rows], [("gpt-5", 9, "chatgpt:u1:w1"), ("gpt-5", 14, "chatgpt:u1:w1")])
        # Records win over token_count events when a file has both
        self.assertEqual(len(xu.session_rows([meta(), tc(10, 9), record("r1"), tc(20, 9)])), 1)

    def test_unknown_creator_and_junk(self):
        rows = xu.session_rows([line("session_meta", {"id": "s"}), "not json", record("r1")])
        self.assertEqual(rows[0][8], "")

    def test_dedupe_copies(self):
        rows = xu.session_rows([meta(), record("r1"), record("r2")]) + xu.session_rows([meta(session="fork"), record("r1")])
        self.assertEqual(sorted(r[7] for r in xu.dedupe_rows(rows)), ["r1", "r2"])

    def test_sessions_and_archive_are_read(self):
        with tempfile.TemporaryDirectory() as tmp:
            codex = pathlib.Path(tmp) / "codex"
            for d, resp in (("sessions/2026/12/14", "r1"), ("archived_sessions", "r2")):
                (codex / d).mkdir(parents=True)
                (codex / d / f"rollout-{resp}.jsonl").write_text(meta() + "\n" + record(resp) + "\n")
            (codex / "history.jsonl").write_text(record("not-a-session") + "\n")
            rows = xu.collect_rows(codex, pathlib.Path(tmp) / "cache", 0)
            self.assertEqual(sorted(r[7] for r in rows), ["r1", "r2"])


class HistoryTests(unittest.TestCase):
    TODAY = datetime.date(2026, 12, 14)

    def row(self, tokens, account, day=None, model="gpt-6.3-astra"):
        day = day or self.TODAY
        ts = int(datetime.datetime.combine(day, datetime.time(12)).timestamp())
        return [ts, model, tokens, 0, 0, 0, "s", f"m{tokens}{account}{day}", account]

    def query(self, db):
        con = sqlite3.connect(db)
        try:
            return con.execute("select day, provider, account, account_name, model, input_tokens, total_tokens, round(cost_usd, 6) from daily_usage order by day, account").fetchall()
        finally:
            con.close()

    def test_daily_rows_per_account_and_model(self):
        prices = {"gpt-6.3-astra": [1e-6, 0, 0, 0]}
        rows = [self.row(100, "a"), self.row(50, "a"), self.row(7, "b", model="gpt-5"), self.row(1, "a", day=datetime.date(2026, 11, 1))]
        daily = common.daily_rows(rows, datetime.date(2026, 12, 1), self.TODAY, prices)
        self.assertEqual(daily[("2026-12-14", "a", "gpt-6.3-astra")], [150, 0, 0, 0, 150, 150e-6])
        self.assertEqual(daily[("2026-12-14", "b", "gpt-5")][5], 0.0)  # unpriced
        self.assertEqual(len(daily), 2)  # before `since` is left out

    def test_upsert_never_shrinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = pathlib.Path(tmp) / "sub/usage.sqlite"
            key = ("2026-12-14", "acct", "gpt-6.3-astra")
            common.record_daily(db, "codex", {key: [10, 1, 2, 0, 13, 0.5]}, {"acct": "home"}, now=1)
            common.record_daily(db, "codex", {key: [40, 1, 2, 0, 43, 0.9]}, {}, now=2)
            # A later run that sees fewer tokens (transcript cleaned up) keeps the larger day
            common.record_daily(db, "codex", {key: [5, 0, 0, 0, 5, 0.1]}, {"acct": "home"}, now=3)
            common.record_daily(db, "claude", {key: [1, 0, 0, 0, 1, 0.0]}, {}, now=3)
            self.assertEqual(self.query(db), [
                ("2026-12-14", "claude", "acct", "", "gpt-6.3-astra", 1, 1, 0.0),
                ("2026-12-14", "codex", "acct", "home", "gpt-6.3-astra", 40, 43, 0.9),
            ])
            con = sqlite3.connect(db)
            self.assertEqual(con.execute("select updated_at from daily_usage where provider='codex'").fetchone()[0], 2)
            con.close()

    def test_record_report_single_account_owns_unattributed_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = pathlib.Path(tmp) / "usage.sqlite"
            common.record_report(db, "codex", [self.row(10, ""), self.row(5, "k")], [{"id": "home", "uuid": "k"}], self.TODAY, {})
            self.assertEqual([(r[2], r[3], r[6]) for r in self.query(db)], [("k", "home", 15)])

    def test_record_report_survives_a_broken_db(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = pathlib.Path(tmp) / "usage.sqlite"
            db.write_text("not a database")
            err = io.StringIO()
            with unittest.mock.patch("sys.stderr", err):
                common.record_report(db, "codex", [self.row(10, "k")], [{"id": "home", "uuid": "k"}], self.TODAY, {})
            self.assertIn("not recorded", err.getvalue())


class BillingTests(unittest.TestCase):
    def test_switch_log_bills_turns_to_the_live_account(self):
        rows = xu.session_rows([meta("u1", "w1"), record("r1", ts="2026-12-14T09:00:00Z"), record("r2", ts="2026-12-14T11:00:00Z")])
        switch = datetime.datetime(2026, 12, 14, 10, tzinfo=datetime.timezone.utc).timestamp()
        billed = xu.bill_rows(rows, [(switch, "chatgpt:u2:w1")])
        # Before the first logged switch the session's creator pays
        self.assertEqual([r[8] for r in billed], ["chatgpt:u1:w1", "chatgpt:u2:w1"])
        self.assertEqual(xu.bill_rows(rows, []), rows)

    def test_live_account_is_logged_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = pathlib.Path(tmp)
            (store / "live.jsonl").write_text('{"at": 5, "account": "a"}\nnot json\n{"at": 2, "account": "b"}\n')
            switches = xu.read_switches(store)
            self.assertEqual(switches, [(2.0, "b"), (5.0, "a")])
            self.assertEqual(xu.note_live(store, switches, "a", 9), switches)
            switches = xu.note_live(store, switches, "c", 9)
            self.assertEqual(xu.read_switches(store), switches)
            self.assertEqual(switches[-1], (9.0, "c"))
            self.assertEqual(xu.read_switches(store / "missing"), [])

    def test_per_account_homes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            codex, homes = root / "codex", root / "homes"
            (codex / "sessions").mkdir(parents=True)
            (codex / "sessions/a.jsonl").write_text(meta("u1", "w1") + "\n" + record("r1") + "\n")
            home = homes / "plus2"
            (home / "sessions").mkdir(parents=True)
            (home / "auth.json").write_text(json.dumps(auth("u2", "w2")))
            # A session resumed in the other home: its copied record stays with u1
            (home / "sessions/b.jsonl").write_text("\n".join([meta("u1", "w1"), record("r1"), record("r2")]) + "\n")
            rows = xu.collect_rows(codex, root / "cache", 0, homes)
            self.assertEqual(sorted((r[7], r[8]) for r in rows), [("r1", "chatgpt:u1:w1"), ("r2", "chatgpt:u2:w2")])
            # No homes folder: the main home only
            self.assertEqual(len(xu.collect_rows(codex, root / "cache", 0, root / "none")), 1)


class EndToEndTests(unittest.TestCase):
    def test_offline_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            store, codex, cache, db = root / "store", root / "codex", root / "cache", root / "usage.sqlite"
            for name, user in (("home", "u1"), ("work", "u2")):
                (store / name).mkdir(parents=True)
                (store / name / "auth.json").write_text(json.dumps(auth(user, "w1")))
            (store / "home/usage.json").write_text(json.dumps({"fetched_at": 1, "rate_limit": PAYLOAD["rate_limit"]}))
            codex.mkdir()
            (codex / "auth.json").write_text(json.dumps(auth("u2", "w1", plan="pro")))
            # A minute ago: before the live account this run logs
            now = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=1)).isoformat()
            sessions = codex / "sessions/x"
            sessions.mkdir(parents=True)
            (sessions / "a.jsonl").write_text("\n".join([meta("u1", "w1", "s1"), record("r1", inp=100, cached=0, out=0, ts=now)]) + "\n")
            (sessions / "b.jsonl").write_text("\n".join([meta("u2", "w1", "s2"), record("r2", inp=30, cached=0, out=0, ts=now, session="s2")]) + "\n")
            out = io.StringIO()
            with redirect_stdout(out):
                xu.main(["--store", str(store), "--codex-dir", str(codex), "--homes", str(root / "homes"), "--cache-dir", str(cache), "--offline", "--db", str(db)])
            r = json.loads(out.getvalue())
            home, work = r["accounts"]
            self.assertEqual((home["active"], work["active"], work["plan"]), (False, True, "pro"))
            self.assertEqual([l["kind"] for l in home["limits"]], ["session", "weekly_all"])
            self.assertEqual((home["tokens"]["today"], work["tokens"]["today"], r["total"]["today"]), (100, 30, 130))
            con = sqlite3.connect(db)
            self.assertEqual(sorted(con.execute("select account_name, total_tokens from daily_usage where provider = 'codex'").fetchall()), [("home", 100), ("work", 30)])
            con.close()


class ShellWiringTests(unittest.TestCase):
    def test_provider_runs_the_helper(self):
        qml = (ROOT / "Services/System/ModelUsage/CodexProvider.qml").read_text()
        self.assertIn('"/Scripts/python/src/model-usage/codex-usage.py"', qml)
        self.assertIn("--cache-dir", qml)
        self.assertTrue(SCRIPT.exists())


if __name__ == "__main__":
    unittest.main()
