import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Services.UI
import qs.Widgets

// One column of the AI usage panel: an account (Claude) or a whole provider.
// See "Pace and columns" in Helpers/ModelUsageLogic.js for the column shape.
NBox {
  id: root

  required property var column

  // Cached limits older than this say when they were fetched
  readonly property bool staleData: column.fetchedAtMs > 0 && Time.now.getTime() - column.fetchedAtMs > 10 * 60000

  implicitHeight: content.implicitHeight + Style.margin2L

  ColumnLayout {
    id: content
    anchors.fill: parent
    anchors.margins: Style.marginL
    spacing: Style.marginM

    RowLayout {
      Layout.fillWidth: true
      spacing: Style.marginS

      NText {
        text: root.column.title
        pointSize: Style.fontSizeL
        font.weight: Style.fontWeightBold
        color: ShellColors.mOnSurface
        elide: Text.ElideRight
        Layout.maximumWidth: root.width * 0.5
      }

      NText {
        visible: root.column.subtitle !== ""
        text: root.column.subtitle
        pointSize: Style.fontSizeS
        color: ShellColors.mOnSurfaceVariant
      }

      Item {
        Layout.fillWidth: true
      }

      // One chip on the name row, so every card's gauges start at the same height:
      // the account in use, or why the limits may be out of date (full text on hover)
      Rectangle {
        id: chip
        readonly property bool warn: root.column.status !== ""
        readonly property color tint: warn ? ShellColors.mError : (root.column.active ? ShellColors.mPrimary : ShellColors.mOnSurfaceVariant)
        readonly property string fullText: {
          const parts = [];
          if (warn)
            parts.push(I18n.tr("model-usage.account-status." + root.column.status));
          if (root.staleData)
            parts.push(I18n.tr("model-usage.updated", {
                                 "time": Time.formatRelativeTime(new Date(root.column.fetchedAtMs))
                               }));
          return parts.join(" · ");
        }

        visible: warn || root.staleData || root.column.active
        color: Qt.alpha(tint, 0.15)
        radius: Style.radiusXS
        implicitWidth: chipText.implicitWidth + Style.marginL
        implicitHeight: chipText.implicitHeight + Style.marginXS
        Layout.maximumWidth: root.width * 0.45

        NText {
          id: chipText
          anchors.centerIn: parent
          width: Math.min(implicitWidth, chip.Layout.maximumWidth - Style.marginL)
          text: chip.warn ? I18n.tr("model-usage.account-status-short." + root.column.status) : (root.staleData ? Time.formatRelativeTime(new Date(root.column.fetchedAtMs)) : I18n.tr("model-usage.active"))
          pointSize: Style.fontSizeXS
          font.weight: Style.fontWeightSemiBold
          color: chip.tint
          elide: Text.ElideRight
        }

        MouseArea {
          anchors.fill: parent
          hoverEnabled: chip.fullText !== ""
          onEntered: TooltipService.show(chip, chip.fullText)
          onExited: TooltipService.hide()
        }
      }
    }

    RowLayout {
      visible: root.column.limits.length > 0
      Layout.fillWidth: true
      spacing: Style.marginS

      Repeater {
        model: root.column.limits

        UsageGauge {
          required property var modelData
          limit: modelData
          bubbling: root.column.active
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.alignment: Qt.AlignTop
        }
      }
    }

    NDivider {
      visible: root.column.limits.length > 0 && (root.column.tiles.length > 0 || !!root.column.chart)
      Layout.fillWidth: true
    }

    UsageTiles {
      visible: root.column.tiles.length > 0
      tiles: root.column.tiles
      Layout.fillWidth: true
    }

    UsageWeekChart {
      visible: !!root.column.chart
      chart: root.column.chart
      Layout.fillWidth: true
    }

    UsageModels {
      models: root.column.models
      Layout.fillWidth: true
    }
  }
}
