import QtQuick
import QtQuick.Layouts
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Services.System
import qs.Services.UI
import qs.Widgets

// One column of the AI usage panel: an account (Claude, Codex) or a whole provider.
// See "Pace and columns" in Helpers/ModelUsageLogic.js for the column shape. The weekly
// limit is a capsule with its numbers beside it, the other limits slim bars under it
// (see cardLimits). A compact card (the overview tab) shows only the limits.
NBox {
  id: root

  required property var column
  property bool compact: false

  readonly property var layout: ModelUsageLogic.cardLimits(column.limits)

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

    // The weekly capsule with its numbers beside it
    RowLayout {
      visible: !!root.layout.hero
      Layout.fillWidth: true
      spacing: Style.marginL

      UsageGauge {
        id: weeklyGauge
        limit: root.layout.hero || ModelUsageLogic.emptyLimit("weekly")
        bubbling: root.column.active
        labels: false
        capsuleWidth: 34
        capsuleHeight: 64
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        spacing: Style.marginXXS

        NText {
          text: weeklyGauge.known ? I18n.tr("model-usage.percent-left", {
                                              "percent": Math.round(weeklyGauge.levels.left)
                                            }) : "—"
          pointSize: Style.fontSizeL
          font.weight: Style.fontWeightBold
          color: weeklyGauge.tone
        }

        NText {
          Layout.fillWidth: true
          text: [ModelUsageService.limitLabel(weeklyGauge.limit), weeklyGauge.resetText.trim()].filter(t => t !== "").join(" · ")
          pointSize: Style.fontSizeXS
          color: ShellColors.mOnSurfaceVariant
          elide: Text.ElideRight
        }
      }
    }

    Repeater {
      model: root.layout.bars

      UsageLimitBar {
        required property var modelData
        limit: modelData
        Layout.fillWidth: true
      }
    }

    NDivider {
      visible: !root.compact && root.column.limits.length > 0 && (root.column.tiles.length > 0 || !!root.column.chart)
      Layout.fillWidth: true
    }

    UsageTiles {
      visible: !root.compact && root.column.tiles.length > 0
      tiles: root.column.tiles
      Layout.fillWidth: true
    }

    UsageWeekChart {
      visible: !root.compact && !!root.column.chart
      chart: root.column.chart
      Layout.fillWidth: true
    }

    UsageModels {
      visible: !root.compact
      models: root.column.models
      Layout.fillWidth: true
    }
  }
}
