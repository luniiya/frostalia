import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import "../Helpers/BatteryLiquid.js" as BatteryLiquid
import qs.Commons

// Battery level as liquid in a container: two waves sliding sideways, rising and falling with the charge.
// Size it from the parent; the empty part shows backgroundColor.
Item {
  id: root

  required property real percentage
  required property bool ready
  required property bool charging

  property color backgroundColor: ShellColors.mSurface
  property color liquidColor: ShellColors.mPrimary
  property real radius: Math.min(width, height) / 2
  // Optional level mark in percent (0-100), e.g. where a usage limit should be by now; -1 hides it.
  // Drawn as graduation ticks in the liquid's color, a darker shade of it under the surface.
  property real markerPercentage: -1
  // Optional glow along the inside of the walls, breathing slowly, e.g. for a used-up limit;
  // transparent for none
  property color glowColor: "transparent"

  readonly property real fraction: BatteryLiquid.fillFraction(percentage, ready)
  readonly property real amplitude: BatteryLiquid.waveAmplitude(width, height)
  readonly property real wavelength: Math.max(1, width)
  readonly property real itemHeight: BatteryLiquid.waveItemHeight(height, amplitude)
  readonly property real liquidTop: BatteryLiquid.waveItemY(fraction, height, amplitude) + amplitude
  readonly property real liquidHeight: Math.max(0, height - liquidTop)
  readonly property bool bubbling: charging && animating
  readonly property bool animating: visible && !Settings.data.general.animationDisabled && fraction > 0 && fraction < 1

  // Waves: 0-1 through their cycle, smooth on large gauges, stepped on small ones
  readonly property bool stepped: animating && BatteryLiquid.wavesStepped(width)
  readonly property bool smooth: animating && !BatteryLiquid.wavesStepped(width)
  readonly property int backDuration: charging ? 3800 : 7500
  readonly property int frontDuration: charging ? 2500 : 5000
  property real backPhase: 0
  property real frontPhase: 0

  onSteppedChanged: WaveClock.users += stepped ? 1 : -1
  Component.onDestruction: {
    if (stepped)
      WaveClock.users--;
  }

  Connections {
    target: WaveClock
    enabled: root.stepped
    function onTick(elapsedMs) {
      root.backPhase = BatteryLiquid.advancePhase(root.backPhase, elapsedMs, root.backDuration);
      root.frontPhase = BatteryLiquid.advancePhase(root.frontPhase, elapsedMs, root.frontDuration);
    }
  }

  NumberAnimation on backPhase {
    running: root.smooth
    from: 0
    to: 1
    duration: root.backDuration
    loops: Animation.Infinite
  }

  NumberAnimation on frontPhase {
    running: root.smooth
    from: 0
    to: 1
    duration: root.frontDuration
    loops: Animation.Infinite
  }

  function polygon(phase) {
    return BatteryLiquid.wavePolygon(wavelength, 2, amplitude, itemHeight, phase).map(p => Qt.point(p.x, p.y));
  }

  Rectangle {
    anchors.fill: parent
    radius: root.radius
    color: root.backgroundColor

    Behavior on color {
      enabled: !ShellColors.isTransitioning
      ColorAnimation {
        duration: Style.animationFast
        easing.type: Easing.InOutQuad
      }
    }
  }

  Item {
    id: liquidLayer
    anchors.fill: parent
    // Clipped to the capsule by an analytic rounded-box mask: a MultiEffect mask goes
    // jagged when the gauge sits on a fractional pixel, as centred layouts put it
    layer.enabled: true
    layer.effect: ShaderEffect {
      property real itemWidth: liquidLayer.width
      property real itemHeight: liquidLayer.height
      property real sourceWidth: liquidLayer.width
      property real sourceHeight: liquidLayer.height
      property real cornerRadius: root.radius
      property real imageOpacity: 1.0
      property int fillMode: 0

      fragmentShader: Qt.resolvedUrl(Quickshell.shellDir + "/Shaders/qsb/rounded_image.frag.qsb")
      supportsAtlasTextures: false
      blending: true
    }

    // Level shared by both waves
    property real levelY: BatteryLiquid.waveItemY(root.fraction, root.height, root.amplitude)

    Behavior on levelY {
      enabled: !Settings.data.general.animationDisabled
      NumberAnimation {
        duration: Style.animationSlow
        easing.type: Easing.OutCubic
      }
    }

    // Back wave: paler, drifting the other way
    Shape {
      id: backWave
      x: root.wavelength * (root.backPhase - 1)
      y: liquidLayer.levelY
      width: root.wavelength * 2
      height: root.itemHeight
      preferredRendererType: Shape.CurveRenderer
      opacity: 0.45

      ShapePath {
        fillColor: root.liquidColor
        strokeColor: "transparent"
        PathPolyline {
          path: root.polygon(Math.PI / 2)
        }
      }
    }

    Shape {
      id: frontWave
      x: -root.wavelength * root.frontPhase
      y: liquidLayer.levelY
      width: root.wavelength * 2
      height: root.itemHeight
      preferredRendererType: Shape.CurveRenderer

      ShapePath {
        fillColor: root.liquidColor
        strokeColor: "transparent"
        PathPolyline {
          path: root.polygon(0)
        }
      }
    }

    // Charging: a few bubbles every so often, rising through the whole container: faint white
    // in the liquid, in the liquid's color above it
    Item {
      anchors.fill: parent

      Repeater {
        model: 4

        Rectangle {
          id: bubble
          property var spec: BatteryLiquid.bubbleSpec(Math.random, root.width, root.height)
          property real progress: 0
          readonly property var pos: BatteryLiquid.bubblePosition(spec, progress, root.height)
          readonly property real above: BatteryLiquid.bubbleAbove(pos.y, root.liquidTop, root.amplitude)

          width: spec.size
          height: spec.size
          radius: spec.size / 2
          x: pos.x - width / 2
          y: pos.y - height / 2
          color: Qt.rgba(1 + (root.liquidColor.r - 1) * above, 1 + (root.liquidColor.g - 1) * above, 1 + (root.liquidColor.b - 1) * above, 1)
          opacity: root.bubbling ? BatteryLiquid.bubbleOpacity(progress, BatteryLiquid.bubblePeakOpacity(above)) : 0

          SequentialAnimation {
            running: root.bubbling
            loops: Animation.Infinite

            // Re-roll the bubble, then wait before it rises; a staggered first start for each one
            ScriptAction {
              script: {
                bubble.progress = 0;
                bubble.spec = BatteryLiquid.bubbleSpec(Math.random, root.width, root.height);
              }
            }
            PauseAnimation {
              duration: bubble.spec.rest * (0.2 + index * 0.3)
            }
            NumberAnimation {
              target: bubble
              property: "progress"
              from: 0
              to: 1
              duration: bubble.spec.duration
              easing.type: Easing.InSine
            }
          }
        }
      }
    }

    // Inner glow: a thick rim in glowColor, blurred; the half that spreads outward is
    // cut off by the mask, the inner half reads as light along the walls
    Rectangle {
      id: glow
      readonly property bool active: root.glowColor.a > 0 && root.visible
      anchors.fill: parent
      radius: root.radius
      color: "transparent"
      border.color: root.glowColor
      border.width: Math.max(2, Math.round(Math.min(root.width, root.height) * 0.12))
      visible: active
      opacity: 0.7
      layer.enabled: active
      layer.effect: MultiEffect {
        blurEnabled: true
        blur: 1.0
        blurMax: 32
      }

      SequentialAnimation on opacity {
        running: glow.active && !Settings.data.general.animationDisabled
        loops: Animation.Infinite
        NumberAnimation {
          to: 0.3
          duration: 1400
          easing.type: Easing.InOutSine
        }
        NumberAnimation {
          to: 0.7
          duration: 1400
          easing.type: Easing.InOutSine
        }
      }
    }

    // Level marker: a ring around the container as if it were a glass cylinder, the
    // front half solid, the back half faint (only the front under the liquid);
    // kept clear of the ends so it never shrinks away
    Shape {
      id: marker
      readonly property bool submerged: BatteryLiquid.markerSubmerged(root.markerPercentage, root.percentage, root.ready)
      readonly property color tint: submerged ? Qt.darker(root.liquidColor, 1.7) : root.liquidColor
      readonly property real thickness: Math.max(1.5, root.height * 0.018)
      property real level: BatteryLiquid.markerY(root.markerPercentage, root.height, root.amplitude, root.radius)
      readonly property var ring: BatteryLiquid.markerRing(level, root.width, root.height, root.radius)

      visible: root.markerPercentage >= 0 && root.ready
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer

      // Back half, seen through the glass; under the liquid it is hidden behind it
      ShapePath {
        strokeColor: marker.submerged ? "transparent" : Qt.alpha(marker.tint, 0.35)
        strokeWidth: marker.thickness
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap
        PathAngleArc {
          centerX: marker.ring.cx
          centerY: marker.level
          radiusX: marker.ring.rx
          radiusY: marker.ring.ry
          startAngle: 180
          sweepAngle: 180
        }
      }

      // Front half
      ShapePath {
        strokeColor: marker.tint
        strokeWidth: marker.thickness
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap
        PathAngleArc {
          centerX: marker.ring.cx
          centerY: marker.level
          radiusX: marker.ring.rx
          radiusY: marker.ring.ry
          startAngle: 0
          sweepAngle: 180
        }
      }

      Behavior on level {
        enabled: !Settings.data.general.animationDisabled
        NumberAnimation {
          duration: Style.animationSlow
          easing.type: Easing.OutCubic
        }
      }
    }
  }
}
