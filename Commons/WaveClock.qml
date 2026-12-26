pragma Singleton
import QtQuick

import Quickshell

// One slow tick shared by all small liquid gauges, so they redraw the bar together.
Singleton {
  id: root

  readonly property int interval: 100
  // Gauges moving right now; the clock stops without any
  property int users: 0

  signal tick(int elapsedMs)

  Timer {
    interval: root.interval
    repeat: true
    running: root.users > 0
    onTriggered: root.tick(root.interval)
  }
}
