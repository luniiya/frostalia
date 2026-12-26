import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Modules.MainScreen
import qs.Services.System
import qs.Widgets

// Details of the enabled AI usage providers, opened from the ModelUsage bar widget.
// Each provider is a row of columns (Claude, Codex: one per saved account) with liquid
// gauges for the rate limits, token tiles and a weekly chart. With more than one
// provider, the first tab (home icon, selected on every open) shows every card at once
// and the spending of all subscriptions together.
SmartPanel {
  id: root

  readonly property var providers: ModelUsageService.enabledProviders
  readonly property bool hasOverall: providers.length > 1
  readonly property var overallColumns: hasOverall ? ModelUsageLogic.overallColumns(providers.map(p => ({
    "id": p.providerId,
    "name": p.providerName,
    "columns": p.columns
  }))) : []
  // Overview cards per row; the panel is as wide as the provider with the most columns
  // or that, so switching tabs keeps the size
  readonly property int overviewColumns: 2
  readonly property int maxColumns: Math.max(1, Math.min(4, Math.max(hasOverall ? overviewColumns : 0, ...providers.map(p => p.columns.length))))

  preferredWidth: Math.round(Math.max(420, 40 + root.maxColumns * 300) * Style.uiScaleRatio)
  preferredHeight: Math.round(720 * Style.uiScaleRatio)

  panelContent: Item {
    id: panelContent

    readonly property var providers: root.providers
    // Tab 0 is the overall tab when there is one; the content is rebuilt on every open,
    // so that is the tab the panel opens on
    readonly property bool overall: root.hasOverall && tabBar.currentIndex === 0
    readonly property var provider: (providers.length > 0 && !overall) ? providers[ModelUsageLogic.clampIndex(tabBar.currentIndex - (root.hasOverall ? 1 : 0), providers.length)] : null
    readonly property var overallTotals: overall ? ModelUsageLogic.overallTotals(providers.map(p => p.spend)) : null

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

        NTabButton {
          icon: "home"
          compact: true
          Layout.preferredWidth: Math.round(Style.baseWidgetSize * 1.6)
          tooltipText: I18n.tr("model-usage.overall")
          tabIndex: 0
          checked: tabBar.currentIndex === 0
        }

        Repeater {
          model: panelContent.providers

          NTabButton {
            required property var modelData
            required property int index
            text: modelData.providerName
            tabIndex: index + 1
            checked: tabBar.currentIndex === index + 1
          }
        }
      }

      NText {
        visible: panelContent.providers.length === 0
        text: I18n.tr("model-usage.no-providers")
        pointSize: Style.fontSizeM
        color: ShellColors.mOnSurfaceVariant
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
        Layout.fillWidth: true
        Layout.topMargin: Style.marginXL
      }

      // Overall: every card of every provider
      Flickable {
        visible: panelContent.overall
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentHeight: overallDetails.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: NScrollBar {
          policy: ScrollBar.AsNeeded
        }

        ColumnLayout {
          id: overallDetails
          width: parent.width
          spacing: Style.marginM

          GridLayout {
            Layout.fillWidth: true
            columns: Math.max(1, Math.min(root.overviewColumns, root.overallColumns.length))
            columnSpacing: Style.marginM
            rowSpacing: Style.marginM

            Repeater {
              model: panelContent.overall ? root.overallColumns : []

              UsageColumn {
                required property var modelData
                column: modelData
                compact: true
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                Layout.alignment: Qt.AlignTop
              }
            }
          }
        }
      }

      // Spending of every subscription together, pinned under the scrolling cards
      NBox {
        visible: panelContent.overall && !!panelContent.overallTotals
        Layout.fillWidth: true
        implicitHeight: spendColumn.implicitHeight + Style.margin2L

        ColumnLayout {
          id: spendColumn
          anchors.fill: parent
          anchors.margins: Style.marginL
          spacing: Style.marginM

          RowLayout {
            spacing: Style.marginS

            NIcon {
              icon: "coins"
              pointSize: Style.fontSizeL
              color: ShellColors.mPrimary
            }

            NText {
              text: I18n.tr("model-usage.all-subscriptions")
              pointSize: Style.fontSizeL
              font.weight: Style.fontWeightSemiBold
              color: ShellColors.mOnSurface
            }
          }

          UsageTiles {
            tiles: panelContent.overallTotals ? panelContent.overallTotals.tiles : []
            Layout.fillWidth: true
          }
        }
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

          // Problem with auth or the API (Claude and Codex report it per account instead)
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

          // Cards wrap onto more rows when the panel is narrower than they need
          GridLayout {
            Layout.fillWidth: true
            columns: ModelUsageLogic.gridColumns(details.width, details.p ? details.p.columns.length : 0, Math.round(260 * Style.uiScaleRatio), Style.marginM)
            columnSpacing: Style.marginM
            rowSpacing: Style.marginM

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
