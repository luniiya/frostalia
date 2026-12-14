#!/usr/bin/env python3
"""Draw a web page as the wallpaper, for the shell's web wallpapers (`.url` files).

    web-wallpaper.py --url URL --snapshot PNG [--dark 0|1] [--data-dir DIR]

Opens the page on every monitor in a click-through window on the background layer,
above the shell's own wallpaper, with WebKitGTK. One web process draws all of them.
A while after the page has loaded, and again after the color mode changes, it saves a
screenshot to PNG; the shell takes the wallpaper's colors, thumbnail and lock screen
picture from that.

Reads one JSON object per line on stdin, sent by Services/UI/WebWallpaperService.qml:
    {"dark": true, "paused": ["0,0", "2560,0"]}
`dark` sets the page's prefers-color-scheme; `paused` hides the page on the monitors
whose top-left corner is listed (logical pixels), so it stops painting behind a
fullscreen window. Exits when stdin closes.

Prints one JSON object per line: {"loaded": url}, {"snapshot": path}, {"error": text}.

Needs WebKit2GTK 4.1, gtk-layer-shell and PyGObject. The parsing below is plain Python
so it can be tested without them (Tests/python/test_web_wallpaper.py).
"""

import argparse
import json
import os
import pathlib
import sys

NAMESPACE = "frostalia-web-wallpaper"
# Give the page's scripts time to fill it in before the screenshot
SNAPSHOT_DELAY_MS = 2500
# A page that failed to load (offline at login, the server restarting) is tried again
RETRY_MS = 15000


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Draw a web page as the wallpaper")
    parser.add_argument("--url", required=True)
    parser.add_argument("--snapshot", required=True, help="PNG to save the screenshot to")
    parser.add_argument("--dark", default="1", choices=("0", "1"))
    parser.add_argument("--fps", type=int, default=0, help="cap the page's animation frames per second (0: no cap)")
    parser.add_argument("--data-dir", default="", help="cookies and local storage (default: next to the snapshot)")
    args = parser.parse_args(argv)
    args.dark = args.dark == "1"
    if not args.data_dir:
        args.data_dir = str(pathlib.Path(args.snapshot).parent / "data")
    return args


def monitor_key(x, y):
    """How the shell names a monitor: its top-left corner, "x,y"."""
    return "%d,%d" % (int(x), int(y))


def parse_state(line):
    """(dark, paused) from a stdin line: dark is True, False or None when absent, paused
    a set of monitor keys. None for a line that is not a JSON object."""
    try:
        message = json.loads(line)
    except (TypeError, ValueError):
        return None
    if not isinstance(message, dict):
        return None
    dark = message.get("dark")
    dark = dark if isinstance(dark, bool) else None
    paused = message.get("paused")
    paused = {str(p) for p in paused} if isinstance(paused, list) else set()
    return dark, paused


def frame_cap_script(fps):
    """JavaScript run in the page before its own: requestAnimationFrame callbacks run at
    most `fps` times a second, all of a frame's together. "" without a cap."""
    if fps <= 0:
        return ""
    return FRAME_CAP_JS.replace("__INTERVAL__", "%.3f" % (1000.0 / fps))


# Pages animate with requestAnimationFrame at the monitor's refresh rate; a wallpaper
# doesn't need that. Callbacks queue up and one timer per frame runs them together, so
# the page wakes `fps` times a second instead of every refresh.
FRAME_CAP_JS = """(() => {
  const interval = __INTERVAL__;
  const nativeRaf = window.requestAnimationFrame.bind(window);
  let queue = new Map();
  let nextId = 1;
  let timer = 0;
  let last = 0;
  const flush = () => {
    timer = 0;
    nativeRaf(time => {
      last = performance.now();
      const callbacks = queue;
      queue = new Map();
      for (const cb of callbacks.values()) {
        try { cb(time); } catch (e) { setTimeout(() => { throw e; }); }
      }
    });
  };
  window.requestAnimationFrame = cb => {
    const id = nextId++;
    queue.set(id, cb);
    if (!timer)
      timer = setTimeout(flush, Math.max(0, last + interval - performance.now()));
    return id;
  };
  window.cancelAnimationFrame = id => { queue.delete(id); };
})();
"""


def split_lines(buffer):
    """Complete lines of a bytes buffer, decoded, and the unfinished rest."""
    *lines, rest = buffer.split(b"\n")
    return [line.decode("utf-8", "replace") for line in lines if line.strip()], rest


def partial_path(snapshot):
    """Where the screenshot is written before it replaces the old one, so readers never
    see half a file."""
    return snapshot + ".part"


def emit(**message):
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def main(argv):
    args = parse_args(argv)
    # A theme without a dark variant baked in, so prefers-color-scheme follows
    # gtk-application-prefer-dark-theme, which the shell switches
    os.environ["GTK_THEME"] = "Adwaita:light"

    import cairo
    import gi

    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    gi.require_version("WebKit2", "4.1")
    gi.require_version("GtkLayerShell", "0.1")
    from gi.repository import Gdk, GLib, Gtk, GtkLayerShell, WebKit2

    if not GtkLayerShell.is_supported():
        emit(error="the compositor has no layer shell")
        return 1

    class Wallpaper:
        def __init__(self):
            self.dark = args.dark
            self.paused = set()
            self.windows = {}  # monitor key -> (window, view)
            self.first_view = None
            self.loaded = False
            self.snapshot_timer = 0
            self.retry_timer = 0
            self.snapshot_wanted = False
            self.stdin_buffer = b""

            Gtk.Settings.get_default().props.gtk_application_prefer_dark_theme = self.dark
            data = pathlib.Path(args.data_dir)
            manager = WebKit2.WebsiteDataManager(base_data_directory=str(data / "data"), base_cache_directory=str(data / "cache"))
            self.context = WebKit2.WebContext.new_with_website_data_manager(manager)
            # A wallpaper shows one page: keep the memory caches small
            self.context.set_cache_model(WebKit2.CacheModel.DOCUMENT_VIEWER)
            self.content = WebKit2.UserContentManager()
            cap = frame_cap_script(args.fps)
            if cap:
                self.content.add_script(WebKit2.UserScript(cap, WebKit2.UserContentInjectedFrames.ALL_FRAMES, WebKit2.UserScriptInjectionTime.START, None, None))
            self.settings = WebKit2.Settings(enable_developer_extras=False, enable_write_console_messages_to_stdout=False, enable_back_forward_navigation_gestures=False, media_playback_requires_user_gesture=True)

            display = Gdk.Display.get_default()
            display.connect("monitor-added", lambda *_: self.sync_monitors())
            display.connect("monitor-removed", lambda *_: GLib.idle_add(self.sync_monitors))
            self.sync_monitors()

            channel = GLib.IOChannel.unix_new(sys.stdin.fileno())
            GLib.io_add_watch(channel, GLib.PRIORITY_DEFAULT, GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR, self.on_stdin)

        def sync_monitors(self):
            display = Gdk.Display.get_default()
            monitors = {}
            for i in range(display.get_n_monitors()):
                monitor = display.get_monitor(i)
                geometry = monitor.get_geometry()
                monitors[monitor_key(geometry.x, geometry.y)] = monitor
            for key in list(self.windows):
                if key not in monitors:
                    window, view = self.windows.pop(key)
                    window.destroy()
                    if view is self.first_view:
                        self.first_view = next((v for _, v in self.windows.values()), None)
            for key, monitor in monitors.items():
                if key not in self.windows:
                    self.windows[key] = self.open(monitor)
            self.apply_paused()
            return False

        def open(self, monitor):
            window = Gtk.Window()
            GtkLayerShell.init_for_window(window)
            GtkLayerShell.set_layer(window, GtkLayerShell.Layer.BACKGROUND)
            GtkLayerShell.set_namespace(window, NAMESPACE)
            GtkLayerShell.set_monitor(window, monitor)
            GtkLayerShell.set_exclusive_zone(window, -1)
            GtkLayerShell.set_keyboard_mode(window, GtkLayerShell.KeyboardMode.NONE)
            for edge in (GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM, GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT):
                GtkLayerShell.set_anchor(window, edge, True)
            # Transparent until the page paints, so the shell's screenshot of it shows through
            visual = window.get_screen().get_rgba_visual()
            if visual is not None:
                window.set_visual(visual)
            window.set_app_paintable(True)
            # Clicks go through to the desktop below
            window.connect("realize", lambda w: w.get_window().input_shape_combine_region(cairo.Region(), 0, 0))

            if self.first_view is None:
                view = WebKit2.WebView(web_context=self.context, settings=self.settings, user_content_manager=self.content)
                self.first_view = view
            else:
                # Same web process as the first page
                view = WebKit2.WebView(related_view=self.first_view, settings=self.settings, user_content_manager=self.content)
            view.set_background_color(Gdk.RGBA(0, 0, 0, 0))
            view.connect("load-changed", self.on_load_changed)
            view.connect("load-failed", self.on_load_failed)
            view.connect("web-process-terminated", self.on_crashed)
            # The page can't open windows or dialogs on the desktop
            view.connect("create", lambda *_: None)
            view.connect("script-dialog", lambda *_: True)
            view.connect("permission-request", lambda _v, request: request.deny() or True)
            window.add(view)
            window.show_all()
            view.load_uri(args.url)
            return window, view

        def on_load_changed(self, view, event):
            if event != WebKit2.LoadEvent.FINISHED or view is not self.first_view:
                return
            if not self.loaded:
                self.loaded = True
                emit(loaded=args.url)
            self.schedule_snapshot()

        def on_load_failed(self, view, _event, uri, error):
            sys.stderr.write("web-wallpaper: could not load %s: %s\n" % (uri, error.message))
            if not self.retry_timer:
                self.retry_timer = GLib.timeout_add(RETRY_MS, self.retry)
            return False

        def retry(self):
            self.retry_timer = 0
            for _, view in self.windows.values():
                view.load_uri(args.url)
            return False

        def on_crashed(self, view, reason):
            sys.stderr.write("web-wallpaper: web process ended (%s), reloading\n" % reason)
            if not self.retry_timer:
                self.retry_timer = GLib.timeout_add(2000, self.retry)

        def schedule_snapshot(self):
            if self.snapshot_timer:
                GLib.source_remove(self.snapshot_timer)
            self.snapshot_timer = GLib.timeout_add(SNAPSHOT_DELAY_MS, self.take_snapshot)

        def take_snapshot(self):
            self.snapshot_timer = 0
            # A hidden page draws nothing: wait until one is shown
            shown = [(k, v) for k, (_, v) in self.windows.items() if k not in self.paused]
            if not self.loaded or not shown:
                self.snapshot_wanted = True
                return False
            self.snapshot_wanted = False
            view = self.first_view if any(v is self.first_view for _, v in shown) else shown[0][1]
            view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions.NONE, None, self.on_snapshot)
            return False

        def on_snapshot(self, view, result):
            try:
                surface = view.get_snapshot_finish(result)
                target = args.snapshot
                pathlib.Path(target).parent.mkdir(parents=True, exist_ok=True)
                surface.write_to_png(partial_path(target))
                os.replace(partial_path(target), target)
            except Exception as error:  # GLib.Error, cairo.Error, OSError
                emit(error="could not save the screenshot: %s" % error)
                return
            emit(snapshot=args.snapshot)

        def apply_paused(self):
            for key, (window, _) in self.windows.items():
                if key in self.paused:
                    window.hide()
                else:
                    window.show_all()
            if self.snapshot_wanted:
                self.schedule_snapshot()

        def on_stdin(self, _channel, condition):
            # Raw reads: a buffered readline could keep lines the watch never fires for
            chunk = b""
            if condition & GLib.IOCondition.IN:
                try:
                    chunk = os.read(sys.stdin.fileno(), 65536)
                except OSError:
                    chunk = b""
            if not chunk:
                Gtk.main_quit()
                return False
            self.stdin_buffer += chunk
            lines, self.stdin_buffer = split_lines(self.stdin_buffer)
            for line in lines:
                self.apply_state(line)
            return True

        def apply_state(self, line):
            state = parse_state(line)
            if state is None:
                sys.stderr.write("web-wallpaper: bad state line: %r\n" % line[:200])
                return
            dark, paused = state
            if dark is not None and dark != self.dark:
                self.dark = dark
                Gtk.Settings.get_default().props.gtk_application_prefer_dark_theme = dark
                # The page restyles for the new mode; the colors follow it
                if self.loaded:
                    self.schedule_snapshot()
            if paused != self.paused:
                self.paused = paused
                self.apply_paused()

    Wallpaper()
    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
