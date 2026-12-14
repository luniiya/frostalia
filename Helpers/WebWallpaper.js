.pragma library

// Web wallpapers: a `.url` file in the renderer's light or dark folder shows a live web
// page instead of a picture. Scripts/python/src/wallpaper/web-wallpaper.py draws the page
// on the background layer above the shell's own wallpaper and saves a screenshot of it,
// which the shell then treats as the picture: WallpaperLayer draws it under the page while
// that loads, theming takes its colors from it, the picker shows it as the thumbnail and
// the lock screen gets it. Services/UI/WebWallpaperService.qml runs the helper, only
// while a web wallpaper is shown. Kept free of QML dependencies for
// Tests/tst_webwallpaper.qml.

var extension = "url";

function isWebPath(path) {
  var p = String(path || "");
  var dot = p.lastIndexOf(".");
  return dot > p.lastIndexOf("/") && p.substring(dot + 1).toLowerCase() === extension;
}

// The page a `.url` file points at: the `URL=` line of an [InternetShortcut] file, else the
// first line that is not blank or a comment. Only http(s) and file pages; "" otherwise.
function parseUrlFile(text) {
  var lines = String(text || "").split(/\r?\n/);
  var found = "";
  for (var i = 0; i < lines.length && !found; i++) {
    var m = /^\s*URL\s*=\s*(.+?)\s*$/i.exec(lines[i]);
    if (m)
      found = m[1];
  }
  for (var j = 0; j < lines.length && !found; j++) {
    var line = lines[j].trim();
    if (line && line[0] !== "#" && line[0] !== ";" && line[0] !== "[")
      found = line;
  }
  return /^(https?|file):\/\/\S+$/i.test(found) ? found : "";
}

// UTF-8 bytes of a string, for hashing paths the way the Rust indexer does
function utf8Bytes(s) {
  var out = [];
  var str = String(s);
  for (var i = 0; i < str.length; i++) {
    var c = str.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
      var d = str.charCodeAt(i + 1);
      if (d >= 0xdc00 && d <= 0xdfff) {
        c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
        i++;
      }
    }
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
    } else if (c < 0x10000) {
      out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    } else {
      out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
  }
  return out;
}

// 32-bit FNV-1a as 8 hex digits; Tools/theming/src/wallpapers.rs (snapshot_name) matches it
function fnv1a32(s) {
  var hash = 0x811c9dc5;
  var bytes = utf8Bytes(s);
  for (var i = 0; i < bytes.length; i++) {
    hash ^= bytes[i];
    hash = Math.imul(hash, 0x01000193);
  }
  var hex = (hash >>> 0).toString(16);
  while (hex.length < 8)
    hex = "0" + hex;
  return hex;
}

// Where the helper saves the screenshot of the page a `.url` file shows
function snapshotPath(path, dir) {
  if (!path || !dir)
    return "";
  return String(dir).replace(/\/+$/, "") + "/" + fnv1a32(String(path)) + ".png";
}

// The picture that stands for a wallpaper: its screenshot for a web wallpaper, else itself
function imageFor(path, dir) {
  return isWebPath(path) ? snapshotPath(path, dir) : String(path || "");
}

// The helper's command line; it opens the page on every monitor. `fps`: the most frames a
// second the page may animate at, 0 for no cap.
function helperCommand(script, url, snapshot, dark, fps) {
  var cap = Math.max(0, Math.floor(Number(fps) || 0));
  return ["python3", String(script), "--url", String(url), "--snapshot", String(snapshot), "--dark", dark ? "1" : "0", "--fps", String(cap)];
}

// Screens whose page is hidden, as "x,y" of their top-left corner in logical pixels (GTK 3
// doesn't report connector names, so the helper matches its monitors by position): those
// with a fullscreen window on their workspace. A hidden page stops painting and its timers
// are throttled. `screens`: [{ x, y, fullscreen }]
function pausedPositions(screens) {
  var out = [];
  for (var i = 0; i < (screens || []).length; i++) {
    var s = screens[i];
    if (s && s.fullscreen)
      out.push(Math.round(s.x) + "," + Math.round(s.y));
  }
  out.sort();
  return out;
}

// One line on the helper's stdin with everything it follows: the color mode and the
// screens to pause
function stateLine(dark, paused) {
  return JSON.stringify({
                          "dark": !!dark,
                          "paused": paused || []
                        }) + "\n";
}

// A line the helper printed: { snapshot: path } once a screenshot is saved, { loaded: url },
// { error: text }; null when it is not one of those
function parseHelperLine(line) {
  var message;
  try {
    message = JSON.parse(String(line));
  } catch (e) {
    return null;
  }
  if (!message || typeof message !== "object")
    return null;
  if (typeof message.snapshot === "string" || typeof message.loaded === "string" || typeof message.error === "string")
    return message;
  return null;
}

// Wait before starting the helper again after it died: 2 s, doubling, at most a minute
function restartDelayMs(failures) {
  var n = Math.max(0, Math.floor(failures || 0));
  return Math.min(60000, 2000 * Math.pow(2, Math.min(n, 5)));
}
