import QtMultimedia
import QtQuick

// An animated wallpaper playing over its still picture (WallpaperSlot). Nothing is shown
// until it plays, so the still never flashes away.
Item {
  id: root

  property string file: ""
  property bool paused: false

  function follow() {
    if (paused)
      player.pause();
    else
      player.play();
  }
  onPausedChanged: follow()
  Component.onCompleted: follow()

  MediaPlayer {
    id: player
    source: root.file ? "file://" + root.file : ""
    loops: MediaPlayer.Infinite
    videoOutput: output
  }

  VideoOutput {
    id: output
    anchors.fill: parent
    fillMode: VideoOutput.PreserveAspectCrop
    visible: player.hasVideo && player.position > 0 && player.error === MediaPlayer.NoError
  }
}
