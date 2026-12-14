import QtQuick
import QtQuick.Layouts
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Services.UI
import qs.Widgets

// One bar per day ({ dates, values, details, todayIndex }); hover a bar for its numbers
RowLayout {
  id: root

  required property var chart

  readonly property real maxValue: Math.max(1, ...(chart ? chart.values : [0]))

  spacing: Style.marginXS

  Repeater {
    model: root.chart ? root.chart.dates : []

    ColumnLayout {
      id: day
      required property string modelData
      required property int index
      readonly property real value: root.chart.values[index] || 0
      readonly property bool isToday: index === root.chart.todayIndex

      Layout.fillWidth: true
      Layout.preferredWidth: 1
      spacing: Style.marginXXS

      Item {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.round(36 * Style.uiScaleRatio)

        Rectangle {
          anchors.bottom: parent.bottom
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.min(parent.width, Math.round(14 * Style.uiScaleRatio))
          height: day.value > 0 ? Math.max(3, parent.height * day.value / root.maxValue) : 2
          radius: Style.radiusXXS
          color: day.isToday ? ShellColors.mPrimary : Qt.alpha(ShellColors.mOnSurfaceVariant, hover.containsMouse ? 0.7 : 0.4)
        }

        MouseArea {
          id: hover
          anchors.fill: parent
          hoverEnabled: true
          onEntered: {
            const detail = root.chart.details[day.index];
            TooltipService.show(parent, I18n.locale.toString(new Date(day.modelData + "T00:00:00"), "dddd d MMM") + "\n" + I18n.tr("model-usage.token-count", {
                                                                                                                                     "count": ModelUsageLogic.formatTokenCount(day.value)
                                                                                                                                   }) + (detail ? " · " + detail : ""));
          }
          onExited: TooltipService.hide()
        }
      }

      NText {
        Layout.alignment: Qt.AlignHCenter
        text: I18n.locale.toString(new Date(day.modelData + "T00:00:00"), "ddd").slice(0, 2)
        pointSize: Style.fontSizeXXS
        font.weight: day.isToday ? Style.fontWeightBold : Style.fontWeightRegular
        color: day.isToday ? ShellColors.mPrimary : ShellColors.mOnSurfaceVariant
      }
    }
  }
}
