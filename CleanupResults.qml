import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Dashboard.js" as Dashboard

Column {
  id: results
  required property var outcome
  property int visibleEntries: 48
  spacing: Style.space(8)
  readonly property bool success: outcome.status === "removed" || outcome.status === "completed"
  DashboardText {
    width: parent.width
    text: ({
      removed: "Cleanup complete", completed: "Policy completed",
      partial: "Cleanup partly completed", skipped: "Cleanup skipped",
      failed: "Cleanup failed", refused: "Cleanup not started",
      uncertain: "Cleanup outcome uncertain"
    })[results.outcome.status] || "Cleanup result"
    font.pixelSize: Style.font.title
    font.bold: true
    color: results.success ? Commons.Color.accent : Commons.Color.warning
  }
  StorageSummary {
    width: parent.width
    visible: results.outcome.estimatedBytes !== undefined && results.outcome.estimatedBytes !== null
    metrics: [{ label: "Estimated size of confirmed removals",
      value: Dashboard.bytes(visible ? results.outcome.estimatedBytes : null) }]
  }
  DashboardText {
    width: parent.width
    text: results.outcome.message || ""
    subdued: true
    visible: text !== ""
  }
  Flow {
    width: parent.width
    spacing: Style.space(8)
    Repeater {
      model: results.outcome.counts ? ["removed", "skipped", "partial", "failed", "uncertain"]
        .filter(function(status) { return results.outcome.counts[status] > 0 }) : []
      Rectangle {
        required property string modelData
        width: countLabel.implicitWidth + Style.space(16)
        height: countLabel.implicitHeight + Style.space(10)
        radius: Style.cornerRadius
        color: Util.alpha(Commons.Color.popups.text, 0.07)
        DashboardText {
          id: countLabel
          anchors.centerIn: parent
          text: results.outcome.counts[parent.modelData] + " " + parent.modelData
        }
      }
    }
  }
  DashboardText {
    width: parent.width
    visible: !!results.outcome.removed && results.outcome.removed.length > 0
    text: "Removed"
    font.bold: true
  }
  Repeater {
    model: (results.outcome.removed || []).slice(0, results.visibleEntries)
    DashboardText {
      required property string modelData
      width: results.width
      text: "✓  " + modelData
      wrapMode: Text.WrapAnywhere
    }
  }
  DashboardText {
    width: parent.width
    visible: !!results.outcome.details && results.outcome.details.length > 0
    text: "Needs attention"
    font.bold: true
  }
  Repeater {
    model: (results.outcome.details || []).slice(0, results.visibleEntries)
    DashboardText {
      required property string modelData
      width: results.width
      text: modelData
      wrapMode: Text.WrapAnywhere
      subdued: true
    }
  }
  DashboardText {
    width: parent.width
    visible: results.visibleEntries < Math.max((results.outcome.removed || []).length, (results.outcome.details || []).length)
    text: "Scroll to see the rest of the receipt."
    subdued: true
  }
  DashboardText { width: parent.width; text: "Reclaimed space was not measured."; subdued: true }
}
