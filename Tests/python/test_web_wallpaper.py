"""Web wallpapers: the helper's argument and stdin parsing, and the shell's wiring to it."""
import importlib.util
import json
import pathlib
import re
import shutil
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts/python/src/wallpaper/web-wallpaper.py"

spec = importlib.util.spec_from_file_location("web_wallpaper", SCRIPT)
web = importlib.util.module_from_spec(spec)
spec.loader.exec_module(web)


class ArgumentTests(unittest.TestCase):
    def test_defaults(self):
        args = web.parse_args(["--url", "https://x", "--snapshot", "/c/web/1.png"])
        self.assertEqual(args.url, "https://x")
        self.assertTrue(args.dark)
        self.assertEqual(args.fps, 0)
        self.assertEqual(args.data_dir, "/c/web/data")

    def test_shell_command_line_parses(self):
        # The flags Helpers/WebWallpaper.js (helperCommand) passes after the script
        args = web.parse_args(["--url", "https://x", "--snapshot", "/c/1.png", "--dark", "0", "--fps", "15"])
        self.assertFalse(args.dark)
        self.assertEqual(args.fps, 15)

    def test_data_dir_override(self):
        args = web.parse_args(["--url", "u", "--snapshot", "/c/1.png", "--data-dir", "/d"])
        self.assertEqual(args.data_dir, "/d")


class StateTests(unittest.TestCase):
    def test_full_state(self):
        self.assertEqual(web.parse_state('{"dark": true, "paused": ["0,0", "2560,0"]}'), (True, {"0,0", "2560,0"}))

    def test_missing_fields(self):
        self.assertEqual(web.parse_state("{}"), (None, set()))
        self.assertEqual(web.parse_state('{"dark": 1, "paused": "0,0"}'), (None, set()))

    def test_not_an_object(self):
        self.assertIsNone(web.parse_state("[true]"))
        self.assertIsNone(web.parse_state("nope"))
        self.assertIsNone(web.parse_state(""))

    def test_monitor_key_matches_the_shell(self):
        # Helpers/WebWallpaper.js pausedPositions rounds to "x,y"
        self.assertEqual(web.monitor_key(2560, 0), "2560,0")
        self.assertEqual(web.monitor_key(0.0, 1440.0), "0,1440")


class LineTests(unittest.TestCase):
    def test_split_lines_keeps_the_unfinished_rest(self):
        self.assertEqual(web.split_lines(b'{"a":1}\n\n{"b":2}\n{"c"'), (['{"a":1}', '{"b":2}'], b'{"c"'))
        self.assertEqual(web.split_lines(b""), ([], b""))

    def test_split_lines_survives_bad_utf8(self):
        lines, rest = web.split_lines(b"\xff\n")
        self.assertEqual(len(lines), 1)
        self.assertEqual(rest, b"")

    def test_partial_path(self):
        self.assertEqual(web.partial_path("/c/1.png"), "/c/1.png.part")


class FrameCapTests(unittest.TestCase):
    def test_no_cap(self):
        self.assertEqual(web.frame_cap_script(0), "")
        self.assertEqual(web.frame_cap_script(-1), "")

    def test_interval(self):
        script = web.frame_cap_script(20)
        self.assertIn("const interval = 50.000;", script)
        self.assertNotIn("__INTERVAL__", script)

    @unittest.skipUnless(shutil.which("node"), "needs node")
    def test_callbacks_of_a_frame_run_together(self):
        # A fake window: native frames run on the next tick, the clock is real
        harness = """
const window = { requestAnimationFrame: cb => setTimeout(() => cb(performance.now()), 0) };
globalThis.window = window;
%s
const hits = [];
window.requestAnimationFrame(t => hits.push("a"));
const dropped = window.requestAnimationFrame(t => hits.push("x"));
window.requestAnimationFrame(t => hits.push("b"));
window.cancelAnimationFrame(dropped);
setTimeout(() => console.log(JSON.stringify(hits)), 100);
""" % web.frame_cap_script(30)
        out = subprocess.run(["node", "-e", harness], capture_output=True, text=True, timeout=20)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(json.loads(out.stdout), ["a", "b"])


class WiringTests(unittest.TestCase):
    def test_service_runs_this_script(self):
        service = (ROOT / "Services/UI/WebWallpaperService.qml").read_text()
        match = re.search(r'Quickshell\.shellDir \+ "/([^"]+)"', service)
        self.assertIsNotNone(match)
        self.assertEqual(ROOT / match.group(1), SCRIPT)

    def test_service_is_started(self):
        self.assertIn("WebWallpaperService.init()", (ROOT / "shell.qml").read_text())

    def test_helper_flags_exist(self):
        helper = (ROOT / "Helpers/WebWallpaper.js").read_text()
        body = helper[helper.index("function helperCommand"):]
        body = body[: body.index("\n}")]
        for flag in re.findall(r'"(--[a-z-]+)"', body):
            self.assertIn('"%s"' % flag, SCRIPT.read_text(), flag)

    def test_compiles(self):
        compile(SCRIPT.read_text(), str(SCRIPT), "exec")


if __name__ == "__main__":
    unittest.main()
