import QtQuick
import QtQuick.Layouts
import Quickshell
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Services.System
import qs.Services.UI
import qs.Widgets

Item {
  id: root

  property ShellScreen screen

  // Widget properties passed from Bar.qml for per-instance settings
  property string widgetId: ""
  property string section: ""
  property int sectionWidgetIndex: -1
  property int sectionWidgetsCount: 0

  property var widgetMetadata: BarWidgetRegistry.widgetMetadata[widgetId] ?? {}
  // Explicit screenName property ensures reactive binding when screen changes
  readonly property string screenName: screen ? screen.name : ""
  property var widgetSettings: {
    if (section && sectionWidgetIndex >= 0 && screenName) {
      var widgets = Settings.getBarWidgetsForScreen(screenName, section)[section];
      if (widgets && sectionWidgetIndex < widgets.length) {
        return widgets[sectionWidgetIndex];
      }
    }
    return {};
  }

  readonly property string barPosition: Settings.getBarPositionForScreen(screenName, section)
  readonly property bool isBarVertical: barPosition === "left" || barPosition === "right"
  readonly property real capsuleHeight: Style.getCapsuleHeightForScreen(screenName, section)
  readonly property real barFontSize: Style.getBarFontSizeForScreen(screenName, section)

  readonly property string displayMode: widgetSettings.displayMode !== undefined ? widgetSettings.displayMode : widgetMetadata.displayMode
  readonly property int cycleIntervalSec: widgetSettings.cycleIntervalSec !== undefined ? widgetSettings.cycleIntervalSec : widgetMetadata.cycleIntervalSec
  readonly property string metric: widgetSettings.metric !== undefined ? widgetSettings.metric : widgetMetadata.metric

  // Which enabled provider is shown; advances in "cycle" mode
  property int cycleIndex: 0
  readonly property var providers: ModelUsageService.enabledProviders
  readonly property var provider: providers.length > 0 ? providers[ModelUsageLogic.clampIndex(cycleIndex, providers.length)] : null

  readonly property string displayText: ModelUsageLogic.barText(provider, metric, Time.now.getTime())

  // Read on hover only, so it uses Date.now() rather than binding to the clock
  readonly property string tooltipText: {
    if (!provider)
      return I18n.tr("model-usage.no-providers");
    const columns = provider.columns;
    const lines = [provider.providerName + (provider.tierLabel !== "" && columns.length < 2 ? " · " + provider.tierLabel : "")];
    for (const c of columns) {
      const indent = columns.length > 1 ? "  " : "";
      if (columns.length > 1)
        lines.push(c.title + (c.subtitle !== "" ? " · " + c.subtitle : "") + (c.active ? " · " + I18n.tr("model-usage.active") : ""));
      for (const l of c.limits) {
        const v = ModelUsageLogic.limitView(l, Date.now());
        lines.push(indent + ModelUsageService.limitLabel(l) + ": " + (v.percent >= 0 ? Math.round(v.percent * 100) + "%" : "—"));
      }
    }
    if (provider.statusText !== "")
      lines.push(provider.statusText);
    if (provider.todayTotalTokens > 0)
      lines.push(I18n.tr("model-usage.tokens-today") + ": " + ModelUsageLogic.formatTokenCount(provider.todayTotalTokens));
    return lines.join("\n");
  }

  readonly property real contentWidth: isBarVertical ? capsuleHeight : content.implicitWidth + Style.margin2M
  readonly property real contentHeight: isBarVertical ? content.implicitHeight + Style.margin2M : capsuleHeight

  implicitWidth: contentWidth
  implicitHeight: contentHeight

  Timer {
    interval: Math.max(2, root.cycleIntervalSec) * 1000
    running: root.displayMode === "cycle" && root.providers.length > 1
    repeat: true
    onTriggered: root.cycleIndex = (root.cycleIndex + 1) % root.providers.length
  }

  NPopupContextMenu {
    id: contextMenu

    model: [
      {
        "label": I18n.tr("common.refresh"),
        "action": "refresh",
        "icon": "refresh"
      },
      {
        "label": I18n.tr("actions.widget-settings"),
        "action": "widget-settings",
        "icon": "settings"
      }
    ]

    onTriggered: action => {
      contextMenu.close();
      PanelService.closeContextMenu(screen);
      if (action === "refresh") {
        ModelUsageService.refresh();
      } else if (action === "widget-settings") {
        BarService.openWidgetSettings(screen, section, sectionWidgetIndex, widgetId, widgetSettings);
      }
    }
  }

  Rectangle {
    id: visualCapsule
    x: Style.pixelAlignCenter(parent.width, width)
    y: Style.pixelAlignCenter(parent.height, height)
    width: root.contentWidth
    height: root.contentHeight
    radius: Style.radiusL
    color: styleFace.loaded ? "transparent" : Style.widgetBackground(root.section, mouseArea.containsMouse ? ShellColors.mHover : Style.capsuleColor)
    border.color: Style.widgetBorder(root.section, Style.capsuleBorderColor)
    border.width: styleFace.loaded ? 0 : Style.capsuleBorderWidth

    // Style face (Keycap: a receipt)
    NStyleFace {
      id: styleFace
      anchors.fill: parent
      view: "ModelUsage"
      host: root
      hovered: mouseArea.containsMouse
      pressed: mouseArea.pressed
      depth: Style.barFaceDepth(root.screen?.name, root.section)
    }

    GridLayout {
      id: content
      anchors.centerIn: parent
      flow: root.isBarVertical ? GridLayout.TopToBottom : GridLayout.LeftToRight
      rows: root.isBarVertical ? 2 : 1
      columns: root.isBarVertical ? 1 : 2
      rowSpacing: Style.marginXS
      columnSpacing: Style.marginS

      NIcon {
        icon: root.provider ? root.provider.providerIcon : "ai"
        pointSize: root.barFontSize
        applyUiScale: false
        color: mouseArea.containsMouse ? ShellColors.mOnHover : ShellColors.mPrimary
        Layout.alignment: Qt.AlignCenter
      }

      NText {
        text: root.displayText
        pointSize: root.barFontSize
        applyUiScale: false
        font.weight: Style.fontWeightSemiBold
        color: mouseArea.containsMouse ? ShellColors.mOnHover : ShellColors.mOnSurface
        Layout.alignment: Qt.AlignCenter
      }
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton

    onClicked: mouse => {
      TooltipService.hide();
      if (mouse.button === Qt.LeftButton) {
        PanelService.getPanel("modelUsagePanel", screen)?.toggle(root);
      } else if (mouse.button === Qt.RightButton) {
        PanelService.showContextMenu(contextMenu, root, screen);
      }
    }
    onEntered: TooltipService.show(root, root.tooltipText, BarService.getTooltipDirection(root.screenName, root.section))
    onExited: TooltipService.hide()
  }
}
