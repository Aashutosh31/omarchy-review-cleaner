import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Dashboard.js" as Dashboard
import "Knowledge.js" as Knowledge

Item {
  id: review
  required property string category
  required property var entries
  required property var metadata
  required property real estimate
  property int retention: 0
  property bool policy: category === "pacman" || category === "journal"
  property bool busy: false
  property bool waiting: false
  property bool expired: false
  property bool readOnly: false
  property string error: ""
  property int topicIndex: 0
  property int visibleEntries: 48
  readonly property var topics: Knowledge.reviewTopics(category, entries)
  readonly property var topic: Knowledge.topic(topics[topicIndex], metadata)
  readonly property string retentionLabel: retention > 0
    ? "Keep " + retention + (retention === 1 ? " version" : " versions") : ""
  signal cancelled()
  signal confirmed()

  DashboardViewport {
    id: scroll
    objectName: "confirmationList"
    anchors.top: parent.top
    anchors.bottom: actions.top
    anchors.bottomMargin: Style.space(8)
    width: parent.width
    onContentYChanged: {
      if (contentY > 0 && contentY + height >= contentHeight - 100 && review.visibleEntries < review.entries.length)
        review.visibleEntries += 48
    }

    StorageSummary {
      width: parent.width
      metrics: [{ label: review.policy ? "Execution mode" : "Selected estimate",
        value: review.policy ? (review.retentionLabel || "Native cleanup policy") : Dashboard.bytes(review.estimate) }]
      note: review.policy ? (review.retention > 0
          ? "The helper rechecks the cache and keeps the newest " + review.retention
            + (review.retention === 1 ? " archive version" : " archive versions")
            + " per package and architecture when the policy runs."
          : "The tool chooses what to remove when the policy runs.")
        : review.entries.length + (review.entries.length === 1 ? " reviewed entry" : " reviewed entries")
          + " · estimate, not measured reclaimed space"
    }

    Column {
      width: parent.width
      visible: !review.policy
      DashboardText { text: "Selected for review"; font.bold: true }
      Repeater {
        model: review.policy ? [] : review.entries.slice(0, review.visibleEntries)
        CandidateRow {
          required property var modelData
          width: parent.width
          entry: modelData
          cache: review.category === "cache"
          showPath: true
        }
      }
      DashboardText {
        width: parent.width
        visible: review.visibleEntries < review.entries.length
        text: "Scroll to inspect the remaining reviewed entries."
        subdued: true
      }
    }

    PanelSeparator { width: parent.width }

    Flow {
      width: parent.width
      visible: review.topics.length > 1
      spacing: Style.space(4)
      Repeater {
        model: review.topics
        Button {
          required property string modelData
          required property int index
          text: Knowledge.topic(modelData, review.metadata).label || "Cleanup details"
          selected: index === review.topicIndex
          focusable: true
          fontSize: Style.font.caption
          onClicked: review.topicIndex = index
        }
      }
    }

    Column {
      width: parent.width
      spacing: Style.space(8)
      Repeater {
        model: [
          { title: "What will happen?", text: review.topic.consequence || "The selected files may be removed." },
          { title: "What stays protected?", text: review.topic.protected },
          { title: "Recovery", text: review.topic.recovery || "Check the application's recovery options before confirming." }
        ]
        Column {
          required property var modelData
          width: parent.width
          spacing: Style.space(3)
          DashboardText { text: parent.modelData.title; font.bold: true }
          DashboardText { width: parent.width; text: parent.modelData.text; subdued: true }
        }
      }
      DashboardText {
        width: parent.width
        text: review.topic.modeLabel + " · " + review.topic.authorization
        color: Commons.Color.accent
        font.pixelSize: Style.font.caption
      }
    }

    KnowledgePanel {
      width: parent.width
      heading: "Full explanation"
      metadata: review.metadata
      keys: [review.topics[review.topicIndex] || "unknown"]
      objectName: "confirmationKnowledgePanel"
      statusText: review.policy ? "The tool chooses what to remove when the policy runs." : ""
    }
    DashboardText { width: parent.width; visible: review.error !== ""; text: review.error; color: Commons.Color.urgent }
  }

  Row {
    id: actions
    anchors.bottom: parent.bottom
    width: parent.width
    spacing: Style.space(8)
    Button {
      width: (parent.width - parent.spacing) / 2
      text: review.busy ? "Hide popup" : "Go back"
      bordered: true
      focusable: true
      onClicked: review.cancelled()
    }
    Button {
      objectName: "confirmCleanupButton"
      width: (parent.width - parent.spacing) / 2
      text: review.readOnly ? "Cleanup disabled" : review.busy ? "Cleanup is running…"
        : review.waiting ? "Waiting for scan…" : "Confirm cleanup"
      foreground: Commons.Color.urgent
      background: Util.alpha(Commons.Color.urgent, 0.12)
      bordered: true
      focusable: true
      enabled: !review.readOnly && !review.busy && !review.waiting && !review.expired
      onClicked: review.confirmed()
    }
  }
}
