import QtQuick
import QtQuick.Layouts
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Services.System
import qs.Services.UI
import qs.Widgets

// One rate limit as liquid in a capsule: what is left and when it resets; hover for
// the pace. Multi-day windows get marks where the liquid should be to stay on pace,
// and a used-up limit glows and counts down inside the empty capsule.
ColumnLayout {
  id: root

  required property var limit
  // Bubbles for the account in use
  property bool bubbling: false
  // The three lines under the capsule; the overview card writes its own beside it
  property bool labels: true
  property real capsuleWidth: 54
  property real capsuleHeight: 112

  readonly property var view: ModelUsageLogic.limitView(limit, Time.now.getTime())
  readonly property var levels: ModelUsageLogic.gaugeLevels(view)
  readonly property bool known: levels.left >= 0
  readonly property color tone: view.status === "full" ? ShellColors.mError : (view.status === "over" ? ShellColors.mTertiary : ShellColors.mPrimary)
  readonly property string resetIn: ModelUsageLogic.formatResetTime(view.resetAt, Time.now.getTime())
  readonly property var countdown: ModelUsageLogic.limitCountdown(view, Time.now.getTime())
  readonly property string paceKey: view.status === "over" && view.allowed < 0 ? "low" : view.status
  // Reset as a clock time, with the weekday when it is more than a day away
  readonly property string resetClock: {
    if (view.resetAt === "")
      return "";
    const at = new Date(view.resetAt);
    const clock = Settings.data.location.use12hourFormat ? "h:mm AP" : "HH:mm";
    return I18n.locale.toString(at, at.getTime() - Time.now.getTime() > 86400000 ? "ddd " + clock : clock);
  }
  // Hover: the pace and the exact reset time, kept off the card
  readonly property string details: [known && view.status !== "unknown" ? I18n.tr("model-usage.pace." + paceKey) : "", resetClock !== "" ? I18n.tr("model-usage.resets-at", {
                                                                                                                                                     "time": resetClock
                                                                                                                                                   }) : ""].filter(t => t !== "").join("\n")

  // Under the capsule, or beside it on an overview card
  readonly property string resetText: {
    if (root.countdown.length > 0)
      return I18n.tr("model-usage.back-at", {
                       "time": root.resetClock
                     });
    if (root.resetIn === "now")
      return I18n.tr("model-usage.resets-now");
    return root.resetIn !== "" ? I18n.tr("model-usage.resets-in", {
                                           "time": root.resetIn
                                         }) : " ";
  }

  spacing: Style.marginXXS

  HoverHandler {
    onHoveredChanged: hovered && root.details !== "" ? TooltipService.show(root, root.details) : TooltipService.hide()
  }

  NLiquidBattery {
    Layout.alignment: Qt.AlignHCenter
    Layout.preferredWidth: Math.round(root.capsuleWidth * Style.uiScaleRatio)
    Layout.preferredHeight: Math.round(root.capsuleHeight * Style.uiScaleRatio)
    Layout.bottomMargin: root.labels ? Style.marginXS : 0
    percentage: root.known ? root.levels.left : 0
    ready: root.known
    charging: root.bubbling
    liquidColor: root.tone
    markerPercentage: root.levels.pace
    backgroundColor: Qt.alpha(ShellColors.mOnSurface, 0.08)
    glowColor: root.countdown.length > 0 ? ShellColors.mError : "transparent"

    // Used up: the empty capsule counts down to the reset, one unit per line
    Column {
      visible: root.countdown.length > 0
      anchors.centerIn: parent

      Repeater {
        model: root.countdown

        NText {
          required property string modelData
          anchors.horizontalCenter: parent.horizontalCenter
          text: modelData
          family: Style.fontFixed
          pointSize: Style.fontSizeM
          font.weight: Style.fontWeightSemiBold
          color: ShellColors.mOnSurface
        }
      }
    }
  }

  // Three lines in every gauge, so gauges side by side stay level
  NText {
    visible: root.labels
    Layout.alignment: Qt.AlignHCenter
    text: root.known ? I18n.tr("model-usage.percent-left", {
                                 "percent": Math.round(root.levels.left)
                               }) : "—"
    pointSize: Style.fontSizeL
    font.weight: Style.fontWeightBold
    color: root.tone
  }

  NText {
    visible: root.labels
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignHCenter
    text: ModelUsageService.limitLabel(root.limit)
    pointSize: Style.fontSizeXS
    color: ShellColors.mOnSurfaceVariant
    elide: Text.ElideRight
  }

  NText {
    visible: root.labels
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignHCenter
    text: root.resetText
    pointSize: Style.fontSizeXS
    color: ShellColors.mOnSurfaceVariant
    elide: Text.ElideRight
  }
}
