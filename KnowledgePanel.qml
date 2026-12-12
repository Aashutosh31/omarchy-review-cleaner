import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Knowledge.js" as Knowledge

Rectangle {
  id: panel
  required property var metadata
  required property var keys
  property string topicKey: keys[0] || "unknown"
  property bool expanded: false
  property string statusText: ""
  property string heading: "About this cleanup"
  readonly property var topic: Knowledge.topic(topicKey, metadata)
  implicitHeight: body.implicitHeight + Style.space(12)
  radius: Style.cornerRadius
  color: Util.alpha(Commons.Color.popups.text, 0.06)

  Column {
    id: body
    x: Style.space(6)
    y: Style.space(6)
    width: parent.width - Style.space(12)
    spacing: Style.space(4)

    CategoryRow {
      width: parent.width
      heading: panel.expanded ? "Hide cleanup guide" : panel.heading
      summary: panel.topic.contents || "Cleanup scope and safety notes"
      symbol: panel.expanded ? "−" : "󰂺"
      onClicked: panel.expanded = !panel.expanded
    }

    Flow {
      width: parent.width
      visible: panel.expanded && panel.keys.length > 1
      spacing: Style.space(4)
      Repeater {
        model: panel.expanded ? panel.keys : []
        Button {
          required property string modelData
          text: Knowledge.topic(modelData, panel.metadata).label || "Cache information"
          selected: panel.topicKey === modelData
          focusable: true
          fontSize: Style.font.caption
          onClicked: panel.topicKey = modelData
        }
      }
    }

    DashboardViewport {
      width: parent.width
      visible: panel.expanded
      height: Math.min(contentHeight, Style.space(200))
      KnowledgeExplanation {
        objectName: "inspectionExplanation"
        width: parent.width
        topic: panel.topic
        statusText: panel.statusText
        foreground: Commons.Color.popups.text
        muted: Util.alpha(Commons.Color.popups.text, 0.76)
        accent: Commons.Color.accent
      }
    }
  }
}
