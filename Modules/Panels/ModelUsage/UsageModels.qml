import QtQuick
import QtQuick.Layouts
import "../../../Helpers/ModelUsageLogic.js" as ModelUsageLogic
import qs.Commons
import qs.Widgets

// Tokens per model, biggest first: [{ name, tokens }]
ColumnLayout {
  id: root

  required property var models
  property int maxRows: 3

  visible: models.length > 0
  spacing: Style.marginXXS

  Repeater {
    model: root.models.slice(0, root.maxRows)

    RowLayout {
      required property var modelData
      Layout.fillWidth: true

      NText {
        text: modelData.name
        pointSize: Style.fontSizeXS
        color: ShellColors.mOnSurfaceVariant
        Layout.fillWidth: true
        elide: Text.ElideRight
      }
      NText {
        text: ModelUsageLogic.formatTokenCount(modelData.tokens)
        pointSize: Style.fontSizeXS
        font.weight: Style.fontWeightSemiBold
        color: ShellColors.mOnSurface
      }
    }
  }
}
