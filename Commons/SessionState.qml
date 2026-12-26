pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "../Helpers/SessionState.js" as SessionLogic

// Things the user started that have to outlive a shell restart or reload, but not a
// reboot: running timers, keep awake. The file is in XDG_RUNTIME_DIR, which the system
// empties at boot. For anything that should stay after a reboot use ShellState or Settings.
Singleton {
  id: root

  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  property var _state: ({})

  // The value stored under `key`, or null
  function get(key) {
    const value = _state[key];
    return value === undefined ? null : value;
  }

  // Store a JSON value; null removes it
  function set(key, value) {
    const next = SessionLogic.withValue(_state, key, value);
    if (JSON.stringify(next) === JSON.stringify(_state))
      return;
    _state = next;
    if (runtimeDir !== "")
      file.setText(JSON.stringify(next));
  }

  // Blocking, so state is there before anything asks and is on disk (tmpfs) before a kill
  FileView {
    id: file
    path: root.runtimeDir !== "" ? root.runtimeDir + "/frostalia-session.json" : ""
    blockLoading: true
    blockWrites: true
    printErrors: false
    onSaveFailed: error => Logger.e("SessionState", "Could not save:", error)
  }

  Component.onCompleted: _state = SessionLogic.parse(file.text())
}
