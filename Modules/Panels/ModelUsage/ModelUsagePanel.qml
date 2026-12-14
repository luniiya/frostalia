import QtQuick
import QtQuick.Layouts
import Quickshell
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Modules.MainScreen
import qs.Services.System
import qs.Widgets

// Details of the enabled AI usage providers, opened from the ModelUsage bar widget.
// Each provider is a row of columns (Claude: one per saved account) with liquid
// gauges for the rate limits, token tiles and a weekly chart.
SmartPanel {
  id: root

  // Wide enough for the provider with the most columns, so switching tabs keeps the size
  readonly property int maxColumns: Math.max(1, ...ModelUsageService.enabledProviders.map(p => p.columns.length))

  preferredWidth: Math.round(Math.max(420, 40 + root.maxColumns * 300) * Style.uiScaleRatio)
  preferredHeight: Math.round(720 * Style.uiScaleRatio)

  panelContent: Item {
    id: panelContent

    readonly property var providers: ModelUsageService.enabledProviders
    readonly property var provider: providers.length > 0 ? providers[ModelUsageLogic.clampIndex(tabBar.currentIndex, providers.length)] : null

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.marginL
      spacing: Style.marginM

      // Header
      NBox {
        Layout.fillWidth: true
        implicitHeight: headerRow.implicitHeight + Style.margin2M

        RowLayout {
          id: headerRow
          anchors.fill: parent
          anchors.margins: Style.marginM
          spacing: Style.marginM

          NIcon {
            icon: "ai"
            pointSize: Style.fontSizeXXL
            color: ShellColors.mPrimary
          }

          NText {
            text: I18n.tr("model-usage.title")
            pointSize: Style.fontSizeL
            font.weight: Style.fontWeightBold
            color: ShellColors.mOnSurface
            Layout.fillWidth: true
          }

          NIconButton {
            icon: "refresh"
            tooltipText: I18n.tr("common.refresh")
            baseSize: Style.baseWidgetSize * 0.8
            onClicked: ModelUsageService.refresh()
          }

          NIconButton {
            icon: "close"
            tooltipText: I18n.tr("common.close")
            baseSize: Style.baseWidgetSize * 0.8
            onClicked: root.close()
          }
        }
      }

      NTabBar {
        id: tabBar
        Layout.fillWidth: true
        visible: panelContent.providers.length > 1
        distributeEvenly: true

        Repeater {
          model: panelContent.providers

          NTabButton {
            required property var modelData
            required property int index
            text: modelData.providerName
            tabIndex: index
            checked: tabBar.currentIndex === index
          }
        }
      }

      NText {
        visible: !panelContent.provider
        text: I18n.tr("model-usage.no-providers")
        pointSize: Style.fontSizeM
        color: ShellColors.mOnSurfaceVariant
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
        Layout.fillWidth: true
        Layout.topMargin: Style.marginXL
      }

      Flickable {
        visible: !!panelContent.provider
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentHeight: details.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
          id: details
          width: parent.width
          spacing: Style.marginM

          readonly property var p: panelContent.provider

          NText {
            visible: details.p && !details.p.ready && details.p.statusText === ""
            text: I18n.tr("model-usage.waiting")
            pointSize: Style.fontSizeS
            color: ShellColors.mOnSurfaceVariant
          }

          // Problem with auth or the API (Claude reports it per account instead)
          NBox {
            visible: details.p && details.p.statusText !== "" && details.p.columns.every(c => c.status === "")
            Layout.fillWidth: true
            color: Qt.alpha(ShellColors.mError, 0.12)
            implicitHeight: statusColumn.implicitHeight + Style.margin2L

            ColumnLayout {
              id: statusColumn
              anchors.fill: parent
              anchors.margins: Style.marginL
              spacing: Style.marginXS

              NText {
                text: details.p ? details.p.statusText : ""
                pointSize: Style.fontSizeM
                font.weight: Style.fontWeightSemiBold
                color: ShellColors.mError
              }

              NText {
                text: details.p ? details.p.helpText : ""
                pointSize: Style.fontSizeXS
                color: ShellColors.mOnSurfaceVariant
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
              }
            }
          }

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.marginM

            Repeater {
              model: details.p ? details.p.columns : []

              UsageColumn {
                required property var modelData
                column: modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.alignment: Qt.AlignTop
              }
            }
          }

          // Every account together
          NBox {
            visible: details.p && !!details.p.totals
            Layout.fillWidth: true
            implicitHeight: totalsColumn.implicitHeight + Style.margin2L

            ColumnLayout {
              id: totalsColumn
              anchors.fill: parent
              anchors.margins: Style.marginL
              spacing: Style.marginM

              RowLayout {
                spacing: Style.marginS

                NIcon {
                  icon: "users"
                  pointSize: Style.fontSizeL
                  color: ShellColors.mPrimary
                }

                NText {
                  text: I18n.tr("model-usage.all-accounts")
                  pointSize: Style.fontSizeL
                  font.weight: Style.fontWeightSemiBold
                  color: ShellColors.mOnSurface
                }
              }

              UsageTiles {
                tiles: details.p && details.p.totals ? details.p.totals.tiles : []
                Layout.fillWidth: true
              }

              UsageModels {
                models: details.p && details.p.totals ? details.p.totals.models : []
                Layout.fillWidth: true
              }
            }
          }
        }
      }
    }
  }
}
