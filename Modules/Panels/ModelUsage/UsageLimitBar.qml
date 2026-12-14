import QtQuick
import QtQuick.Layouts
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Services.System
import qs.Services.UI
import qs.Widgets

// A secondary limit of a usage card as one slim bar: what is left fills the track, with
// the time until the window resets beside it (hover for the full name and reset time).
RowLayout {
  id: root

  required property var limit
  // Short name in front of the bar: "5h" for the session, the model for a scoped limit
  readonly property string shortLabel: {
    const params = limit.params || {};
    if (limit.kind === "session")
      return I18n.tr("model-usage.session-short");
    if (limit.kind === "scoped" && params.model)
      return params.model;
    if (limit.kind === "window" && params.hours)
      return params.hours + "h";
    return ModelUsageService.limitLabel(limit);
  }
  readonly property string tooltip: [ModelUsageService.limitLabel(limit), resetClock === "" ? "" : I18n.tr("model-usage.resets-at", {
                                                                                                             "time": resetClock
                                                                                                           })].filter(t => t !== "").join(" · ")

  readonly property var view: ModelUsageLogic.limitView(limit, Time.now.getTime())
  readonly property var levels: ModelUsageLogic.gaugeLevels(view)
  readonly property color tone: view.status === "full" ? ShellColors.mError : (view.status === "over" ? ShellColors.mTertiary : ShellColors.mPrimary)
  readonly property string resetIn: ModelUsageLogic.formatResetTime(view.resetAt, Time.now.getTime())
  readonly property string resetClock: view.resetAt === "" ? "" : I18n.locale.toString(new Date(view.resetAt), Settings.data.location.use12hourFormat ? "h:mm AP" : "HH:mm")

  spacing: Style.marginS

  HoverHandler {
    onHoveredChanged: hovered && root.tooltip !== "" ? TooltipService.show(root, root.tooltip) : TooltipService.hide()
  }

  NText {
    text: root.shortLabel
    Layout.maximumWidth: Math.round(110 * Style.uiScaleRatio)
    elide: Text.ElideRight
    pointSize: Style.fontSizeXS
    font.weight: Style.fontWeightSemiBold
    color: ShellColors.mOnSurfaceVariant
  }

  Rectangle {
    id: track
    Layout.fillWidth: true
    Layout.alignment: Qt.AlignVCenter
    implicitHeight: Math.round(6 * Style.uiScaleRatio)
    radius: height / 2
    color: Qt.alpha(ShellColors.mOnSurface, 0.08)

    Rectangle {
      width: track.width * Math.max(0, root.levels.left) / 100
      height: parent.height
      radius: parent.radius
      color: root.tone

      Behavior on width {
        NumberAnimation {
          duration: Style.animationNormal
        }
      }
    }
  }

  NText {
    text: root.levels.left >= 0 ? Math.round(root.levels.left) + "%" + (root.resetIn !== "" && root.resetIn !== "now" ? " · " + root.resetIn : "") : "—"
    pointSize: Style.fontSizeXS
    font.weight: Style.fontWeightSemiBold
    color: root.tone
  }
}
