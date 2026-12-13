import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Dashboard.js" as Dashboard

Rectangle {
  id: summary
  required property var metrics
  property var breakdown: []
  property string note: ""
  readonly property real total: breakdown.reduce(function(sum, segment) { return sum + segment.size }, 0)
  implicitHeight: content.implicitHeight + Style.space(22)
  radius: Style.cornerRadius
  color: Util.alpha(Commons.Color.popups.text, 0.06)

  Column {
    id: content
    x: Style.space(11)
    y: Style.space(11)
    width: parent.width - Style.space(22)
    spacing: Style.space(7)
    Row {
      width: parent.width
      spacing: Style.space(8)
      Repeater {
        model: summary.metrics
        Column {
          required property var modelData
          required property int index
          width: (content.width - Style.space(8) * (summary.metrics.length - 1)) / summary.metrics.length
          spacing: Style.space(4)
          DashboardText { width: parent.width; text: parent.modelData.label; subdued: true }
          DashboardText {
            width: parent.width
            text: parent.modelData.value
            color: parent.index === 0 ? Commons.Color.accent : Commons.Color.popups.text
            font.pixelSize: Math.round(Style.font.title * (parent.index === 0 ? 1.68 : 1.36))
            font.bold: true
          }
        }
      }
    }
    Rectangle {
      width: parent.width
      height: Style.space(6)
      radius: height / 2
      color: Util.alpha(Commons.Color.popups.text, 0.08)
      visible: summary.breakdown.length > 0
      clip: true
      Row {
        anchors.fill: parent
        Repeater {
          model: summary.breakdown
          Rectangle {
            required property var modelData
            width: summary.total > 0 ? content.width * modelData.size / summary.total : 0
            height: parent.height
            color: modelData.color
          }
        }
      }
    }
    Flow {
      width: parent.width
      visible: summary.total > 0
      spacing: Style.space(10)
      Repeater {
        model: summary.breakdown.filter(function(segment) { return segment.size > 0 })
        DashboardText {
          required property var modelData
          text: "● " + modelData.label + " " + Dashboard.bytes(modelData.size)
          color: modelData.color
          font.pixelSize: Style.font.caption
        }
      }
    }
    DashboardText {
      width: parent.width
      visible: summary.note !== ""
      text: summary.note
      subdued: true
      font.pixelSize: Style.font.caption
    }
  }
}
