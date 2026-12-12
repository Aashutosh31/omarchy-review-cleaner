import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Dashboard.js" as Dashboard

Item {
  id: candidate
  required property var entry
  property string description: ""
  property bool cache: false
  property bool selectable: false
  property bool selectionEnabled: true
  property bool checked: false
  property bool advisory: false
  property bool showPath: false
  signal toggled()

  implicitHeight: Math.max(body.implicitHeight + Style.space(12), Style.space(43))
  Button {
    objectName: "candidateSelection"
    anchors.fill: parent
    visible: candidate.selectable
    enabled: candidate.selectionEnabled
    focusable: true
    selected: candidate.checked
    Accessible.name: Dashboard.itemTitle(candidate.entry, candidate.cache)
    Accessible.checkable: true
    Accessible.checked: candidate.checked
    onClicked: candidate.toggled()
  }

  Row {
    id: body
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.leftMargin: Style.space(7)
    anchors.rightMargin: Style.space(7)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(8)

    Rectangle {
      visible: candidate.selectable
      width: Style.space(19)
      height: width
      radius: width / 2
      border.width: 1
      border.color: candidate.checked ? Commons.Color.accent : Util.alpha(Commons.Color.popups.text, 0.50)
      color: candidate.checked ? Commons.Color.accent : "transparent"
      opacity: candidate.selectionEnabled ? 1 : 0.55
      anchors.verticalCenter: parent.verticalCenter
      DashboardText {
        anchors.centerIn: parent
        visible: candidate.checked
        text: "✓"
        font.bold: true
        color: Commons.Color.popups.background
      }
    }
    Column {
      width: Math.max(0, parent.width - valueText.implicitWidth - body.spacing
        - (candidate.selectable ? Style.space(19) + body.spacing : 0))
      spacing: Style.space(2)
      DashboardText {
        width: parent.width
        text: Dashboard.itemTitle(candidate.entry, candidate.cache)
        font.pixelSize: Style.font.body
        wrapMode: Text.WrapAnywhere
      }
      DashboardText {
        width: parent.width
        visible: text !== ""
        text: candidate.showPath ? candidate.entry.path : candidate.description
        wrapMode: Text.WrapAnywhere
        subdued: true
        font.pixelSize: Style.font.bodySmall
      }
    }
    DashboardText {
      id: valueText
      text: candidate.advisory ? "Preview" : Dashboard.bytes(candidate.entry.size)
      subdued: true
      anchors.verticalCenter: parent.verticalCenter
    }
  }
}
