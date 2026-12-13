import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Button {
  id: row
  required property string heading
  required property string summary
  property string value: ""
  property string symbol: ""
  property bool loading: false
  property color tone: Commons.Color.accent
  focusable: true
  Accessible.name: heading + (value ? ", " + value : "")
  implicitHeight: Style.space(49)

  Row {
    anchors.fill: parent
    anchors.leftMargin: Style.space(6)
    anchors.rightMargin: Style.space(6)
    spacing: Style.space(9)

    Rectangle {
      width: Style.space(34)
      height: width
      anchors.verticalCenter: parent.verticalCenter
      radius: Style.cornerRadius
      color: Util.alpha(row.tone, 0.12)

      DashboardText {
        anchors.centerIn: parent
        text: row.symbol
        color: row.tone
        font.pixelSize: Style.font.subtitle
      }
    }

    Column {
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(0, parent.width - Style.space(34) - valueText.width - chevron.width - parent.spacing * 3)
      spacing: Style.space(2)
      DashboardText {
        width: parent.width
        text: row.heading
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        wrapMode: Text.NoWrap
      }
      DashboardText {
        width: parent.width
        text: row.summary
        subdued: true
        font.pixelSize: Style.font.bodySmall
        elide: Text.ElideRight
        wrapMode: Text.NoWrap
      }
    }

    DashboardText {
      id: valueText
      anchors.verticalCenter: parent.verticalCenter
      text: row.value
      subdued: true
    }
    DashboardText {
      id: chevron
      anchors.verticalCenter: parent.verticalCenter
      text: row.loading ? "󰦖" : Commons.I18n.rightToLeft ? "‹" : "›"
      RotationAnimator on rotation {
        running: row.loading && row.visible && !Style.reduceMotion
        from: 0; to: 360
        duration: Style.duration(800)
        loops: Animation.Infinite
      }
      subdued: true
    }
  }
}
