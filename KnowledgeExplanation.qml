import QtQuick
import qs.Commons
import qs.Ui

Column {
  id: explanation

  required property var topic
  required property color foreground
  required property color muted
  required property color accent
  property string family: Style.font.family
  property string statusText: ""
  property bool inspectOnly: false
  property bool technicalOpen: false
  onTopicChanged: technicalOpen = false

  spacing: Style.space(6)

  Text {
    width: explanation.width
    textFormat: Text.PlainText
    text: (explanation.topic.label || "Cache information") + " · "
      + (explanation.inspectOnly ? "Inspection only" : explanation.topic.modeLabel)
    font.family: explanation.family
    font.pixelSize: Style.font.bodySmall
    font.bold: true
    color: explanation.accent
    wrapMode: Text.Wrap
  }

  Text {
    width: explanation.width
    visible: explanation.statusText !== ""
    text: explanation.statusText
    textFormat: Text.PlainText
    font.family: explanation.family
    font.pixelSize: Style.font.bodySmall
    font.bold: true
    color: explanation.foreground
    wrapMode: Text.Wrap
  }

  Repeater {
    model: [
      [explanation.topic.contents, explanation.topic.purpose].filter(Boolean).join(" "),
      "Eligibility: " + explanation.topic.eligibility,
      explanation.topic.consequence ? "After cleanup: " + explanation.topic.consequence : "",
      "What stays: " + explanation.topic.protected,
      explanation.topic.recovery ? "Recovery: " + explanation.topic.recovery : "",
      "Conservative choice: " + explanation.topic.approach
    ].filter(Boolean)

    Text {
      required property string modelData
      width: explanation.width
      text: modelData
      textFormat: Text.PlainText
      font.family: explanation.family
      font.pixelSize: Style.font.bodySmall
      color: explanation.foreground
      wrapMode: Text.Wrap
    }
  }

  Button {
    objectName: "knowledgeTechnicalToggle"
    text: explanation.technicalOpen ? "Hide technical details" : "Technical details"
    focusable: true
    fontSize: Style.font.caption
    foreground: explanation.accent
    onClicked: explanation.technicalOpen = !explanation.technicalOpen
  }

  Text {
    objectName: "knowledgeTechnicalDetails"
    width: explanation.width
    visible: explanation.technicalOpen
    text: "Paths: " + explanation.topic.paths
      + "\nExecution: " + explanation.topic.execution
      + "\nAuthorization: " + explanation.topic.authorization
    textFormat: Text.PlainText
    font.family: explanation.family
    font.pixelSize: Style.font.caption
    color: explanation.muted
    wrapMode: Text.Wrap
  }
}
