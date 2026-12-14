import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Widgets

// Big numbers side by side: [{ label (translation key), value, detail }]
RowLayout {
  id: root

  required property var tiles

  spacing: Style.marginS

  Repeater {
    model: root.tiles

    ColumnLayout {
      required property var modelData
      Layout.fillWidth: true
      Layout.preferredWidth: 1
      spacing: Style.marginXXS

      NText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        text: I18n.tr(modelData.label)
        pointSize: Style.fontSizeXS
        color: ShellColors.mOnSurfaceVariant
      }
      NText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        text: modelData.value
        pointSize: Style.fontSizeL
        font.weight: Style.fontWeightBold
        color: ShellColors.mOnSurface
      }
      NText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        visible: modelData.detail !== ""
        text: modelData.detail
        pointSize: Style.fontSizeXS
        color: ShellColors.mOnSurfaceVariant
      }
    }
  }
}
