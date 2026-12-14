import QtQuick
import QtTest
import "../Helpers/WebWallpaper.js" as WebWallpaper

TestCase {
  name: "WebWallpaper"

  function test_isWebPath_data() {
    return [
          {
            "tag": "url file",
            "path": "/w/dark/hive.url",
            "web": true
          },
          {
            "tag": "upper case",
            "path": "/w/dark/HIVE.URL",
            "web": true
          },
          {
            "tag": "image",
            "path": "/w/dark/a.png",
            "web": false
          },
          {
            "tag": "url in a folder name",
            "path": "/w/site.url/a.png",
            "web": false
          },
          {
            "tag": "folder named url, no extension",
            "path": "/w/x.url/readme",
            "web": false
          },
          {
            "tag": "empty",
            "path": "",
            "web": false
          },
          {
            "tag": "null",
            "path": null,
            "web": false
          }
        ];
  }

  function test_isWebPath(data) {
    compare(WebWallpaper.isWebPath(data.path), data.web);
  }

  function test_parseUrlFile_data() {
    return [
          {
            "tag": "internet shortcut",
            "text": "[InternetShortcut]\nURL=https://example.com/page?a=1\n",
            "url": "https://example.com/page?a=1"
          },
          {
            "tag": "windows line ends and spaces",
            "text": "[InternetShortcut]\r\n  url = http://localhost:8080/  \r\n",
            "url": "http://localhost:8080/"
          },
          {
            "tag": "bare line after comments",
            "text": "# my wallpaper\n; note\n\nhttps://example.org\n",
            "url": "https://example.org"
          },
          {
            "tag": "URL= wins over an earlier bare line",
            "text": "https://first.example\nURL=https://second.example\n",
            "url": "https://second.example"
          },
          {
            "tag": "file page",
            "text": "file:///home/me/wall/index.html",
            "url": "file:///home/me/wall/index.html"
          },
          {
            "tag": "javascript is refused",
            "text": "URL=javascript:alert(1)",
            "url": ""
          },
          {
            "tag": "no scheme",
            "text": "example.com",
            "url": ""
          },
          {
            "tag": "spaces inside",
            "text": "https://example.com/a b",
            "url": ""
          },
          {
            "tag": "only a section header",
            "text": "[InternetShortcut]\n",
            "url": ""
          },
          {
            "tag": "empty",
            "text": "",
            "url": ""
          }
        ];
  }

  function test_parseUrlFile(data) {
    compare(WebWallpaper.parseUrlFile(data.text), data.url);
  }

  // Same values as Tools/theming/src/wallpapers.rs (snapshot_names_match_the_shell)
  function test_fnv1a32_data() {
    return [
          {
            "tag": "empty",
            "s": "",
            "hash": "811c9dc5"
          },
          {
            "tag": "a",
            "s": "a",
            "hash": "e40c292c"
          },
          {
            "tag": "path",
            "s": "/w/dark/hive.url",
            "hash": "37a4df38"
          },
          {
            "tag": "non-ascii and astral",
            "s": "/w/été/🌸.url",
            "hash": "736c549f"
          }
        ];
  }

  function test_fnv1a32(data) {
    compare(WebWallpaper.fnv1a32(data.s), data.hash);
  }

  function test_utf8Bytes() {
    compare(WebWallpaper.utf8Bytes("a"), [0x61]);
    compare(WebWallpaper.utf8Bytes("é"), [0xc3, 0xa9]);
    compare(WebWallpaper.utf8Bytes("€"), [0xe2, 0x82, 0xac]);
    compare(WebWallpaper.utf8Bytes("🌸"), [0xf0, 0x9f, 0x8c, 0xb8]);
  }

  function test_snapshotPath() {
    compare(WebWallpaper.snapshotPath("/w/dark/hive.url", "/c/web-wallpaper"), "/c/web-wallpaper/37a4df38.png");
    compare(WebWallpaper.snapshotPath("/w/dark/hive.url", "/c/web-wallpaper//"), "/c/web-wallpaper/37a4df38.png");
    compare(WebWallpaper.snapshotPath("", "/c"), "");
    compare(WebWallpaper.snapshotPath("/w/a.url", ""), "");
  }

  function test_imageFor() {
    compare(WebWallpaper.imageFor("/w/dark/hive.url", "/c"), "/c/37a4df38.png");
    compare(WebWallpaper.imageFor("/w/dark/a.png", "/c"), "/w/dark/a.png");
    compare(WebWallpaper.imageFor(null, "/c"), "");
  }

  function test_helperCommand() {
    compare(WebWallpaper.helperCommand("/s/web.py", "https://x", "/c/1.png", true, 15), ["python3", "/s/web.py", "--url", "https://x", "--snapshot", "/c/1.png", "--dark", "1", "--fps", "15"]);
    compare(WebWallpaper.helperCommand("/s/web.py", "https://x", "/c/1.png", false, 0).slice(6), ["--dark", "0", "--fps", "0"]);
    // Negative, fractional and missing caps
    compare(WebWallpaper.helperCommand("s", "u", "p", false, -5)[9], "0");
    compare(WebWallpaper.helperCommand("s", "u", "p", false, 29.9)[9], "29");
    compare(WebWallpaper.helperCommand("s", "u", "p", false, undefined)[9], "0");
  }

  function test_pausedPositions() {
    compare(WebWallpaper.pausedPositions([
                                           {
                                             "x": 2560,
                                             "y": 0,
                                             "fullscreen": true
                                           },
                                           {
                                             "x": 0,
                                             "y": 0,
                                             "fullscreen": false
                                           },
                                           {
                                             "x": 0.4,
                                             "y": 1440.2,
                                             "fullscreen": true
                                           }
                                         ]), ["0,1440", "2560,0"]);
    compare(WebWallpaper.pausedPositions([]), []);
    compare(WebWallpaper.pausedPositions(null), []);
    compare(WebWallpaper.pausedPositions([null]), []);
  }

  function test_stateLine() {
    const line = WebWallpaper.stateLine(true, ["0,0"]);
    verify(line.endsWith("\n"));
    compare(line.indexOf("\n"), line.length - 1);
    compare(JSON.parse(line), {
              "dark": true,
              "paused": ["0,0"]
            });
    compare(JSON.parse(WebWallpaper.stateLine(0, null)), {
              "dark": false,
              "paused": []
            });
  }

  function test_parseHelperLine() {
    compare(WebWallpaper.parseHelperLine("{\"snapshot\": \"/c/1.png\"}").snapshot, "/c/1.png");
    compare(WebWallpaper.parseHelperLine("{\"loaded\": \"https://x\"}").loaded, "https://x");
    compare(WebWallpaper.parseHelperLine("{\"error\": \"boom\"}").error, "boom");
    compare(WebWallpaper.parseHelperLine("{\"other\": 1}"), null);
    compare(WebWallpaper.parseHelperLine("{\"snapshot\": 3}"), null);
    compare(WebWallpaper.parseHelperLine("[1, 2]"), null);
    compare(WebWallpaper.parseHelperLine("null"), null);
    compare(WebWallpaper.parseHelperLine("Gtk-WARNING: theme"), null);
    compare(WebWallpaper.parseHelperLine(""), null);
  }

  function test_restartDelayMs() {
    compare(WebWallpaper.restartDelayMs(0), 2000);
    compare(WebWallpaper.restartDelayMs(1), 4000);
    compare(WebWallpaper.restartDelayMs(4), 32000);
    compare(WebWallpaper.restartDelayMs(5), 60000);
    compare(WebWallpaper.restartDelayMs(100), 60000);
    compare(WebWallpaper.restartDelayMs(-3), 2000);
    compare(WebWallpaper.restartDelayMs(undefined), 2000);
  }
}
