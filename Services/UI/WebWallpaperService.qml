pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import "../../Helpers/WebWallpaper.js" as WebWallpaper
import qs.Commons

// Web wallpapers (Helpers/WebWallpaper.js): while the renderer shows a `.url` file, runs
// Scripts/python/src/wallpaper/web-wallpaper.py, which draws the page over the renderer's
// wallpaper on every screen and saves screenshots of it; WallpaperService then shows, themes
// from and publishes the screenshot. Nothing runs while the wallpaper is a picture. The page
// follows the wallpaper's color mode and is hidden on screens with a fullscreen window.
Singleton {
  id: root

  readonly property string script: Quickshell.shellDir + "/Scripts/python/src/wallpaper/web-wallpaper.py"

  // The .url file on screen, the page it points at and where its screenshot goes
  readonly property string path: WallpaperService.rendererEnabled && WebWallpaper.isWebPath(WallpaperService.rendererPath) ? WallpaperService.rendererPath : ""
  property string url: ""
  readonly property string snapshot: path ? WallpaperService.imageFor(path) : ""
  readonly property int fps: Settings.data.wallpaperRenderer.webFps

  readonly property bool dark: WallpaperService.mode === "dark"
  // Top-left corners ("x,y") of the screens with a fullscreen window on their workspace
  readonly property var paused: WebWallpaper.pausedPositions(Quickshell.screens.map(s => {
    const monitor = Hyprland.monitorFor(s);
    const workspace = monitor ? monitor.activeWorkspace : null;
    return {
      "x": s.x,
      "y": s.y,
      "fullscreen": !!(workspace && workspace.hasFullscreen)
    };
  }))

  // What the helper should be running for, "" for nothing; a change restarts it
  readonly property string wantedKey: path && url ? JSON.stringify([path, url, fps]) : ""
  property string runningKey: ""
  property string runningPath: ""
  property bool stopping: false
  property int failures: 0

  function init() {
    Logger.i("WebWallpaper", "Service started");
    sync();
  }

  // Start, stop or restart the helper to match wantedKey
  function sync() {
    if (helper.running) {
      if (runningKey !== wantedKey) {
        stopping = true;
        helper.running = false;
      }
      return;
    }
    if (wantedKey === "") {
      runningKey = "";
      restartTimer.stop();
      return;
    }
    if (restartTimer.running && runningKey === wantedKey)
      return;
    restartTimer.stop();
    start();
  }

  function start() {
    runningKey = wantedKey;
    runningPath = path;
    stopping = false;
    helper.command = WebWallpaper.helperCommand(script, url, snapshot, dark, fps);
    Logger.i("WebWallpaper", "Showing", url);
    helper.running = true;
  }

  function sendState() {
    if (helper.running)
      helper.write(WebWallpaper.stateLine(dark, paused));
  }

  function handleLine(line) {
    const message = WebWallpaper.parseHelperLine(line);
    if (!message) {
      Logger.d("WebWallpaper", line);
      return;
    }
    if (message.loaded !== undefined) {
      failures = 0;
    } else if (message.snapshot !== undefined) {
      WallpaperService.webSnapshotSaved(runningPath);
    } else if (message.error !== undefined) {
      Logger.w("WebWallpaper", message.error);
    }
  }

  onWantedKeyChanged: sync()
  onDarkChanged: sendState()
  onPausedChanged: sendState()

  // The page the .url file points at, read again when the file is edited
  FileView {
    path: root.path
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      const url = WebWallpaper.parseUrlFile(text());
      if (!url)
        Logger.w("WebWallpaper", "No http(s) or file URL in", root.path);
      root.url = url;
    }
    onLoadFailed: root.url = ""
    onPathChanged: {
      if (!path)
        root.url = "";
    }
  }

  // A helper that died on its own comes back after a while, a little later each time
  Timer {
    id: restartTimer
    onTriggered: root.sync()
  }

  Process {
    id: helper
    stdinEnabled: true
    stdout: SplitParser {
      onRead: line => root.handleLine(line)
    }
    stderr: SplitParser {
      onRead: line => {
        // GTK complains about the user's GTK theme, which the page doesn't use
        if (line.indexOf("Gtk-WARNING") < 0 && line.trim() !== "")
          Logger.d("WebWallpaper", line);
      }
    }
    onStarted: root.sendState()
    onExited: exitCode => {
      if (!root.stopping && root.runningKey === root.wantedKey && root.wantedKey !== "") {
        root.failures++;
        restartTimer.interval = WebWallpaper.restartDelayMs(root.failures - 1);
        Logger.w("WebWallpaper", "Helper exited with", exitCode, "- restarting in", restartTimer.interval / 1000, "s");
        restartTimer.restart();
        return;
      }
      root.stopping = false;
      root.sync();
    }
  }
}
