import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Dashboard.js" as Dashboard
import "Knowledge.js" as Knowledge

BarWidget {
  id: root
  moduleName: "aashutosh31.reviewcleaner"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string backendPath: decodeURIComponent(
    Qt.resolvedUrl("scripts/cleaner-backend.sh").toString().replace("file://", ""))
  readonly property int maxReviewedItems: 128
  readonly property int maxCleanupCommandBytes: 65536
  readonly property real maximumScanAge: 5 * 60 * 1000
  readonly property bool developmentPreview: false

  property bool popupOpen: false
  readonly property bool opened: popupOpen
  property string destinationKey: ""
  readonly property var destination: Dashboard.destination(destinationKey)
  readonly property string categoryKey: destination ? destination.category : ""
  readonly property bool policyTab: categoryKey === "pacman" || categoryKey === "journal"
  property var scans: ({})
  property var scanErrors: ({})
  property string scanCategory: ""
  property var pageRequest: null
  readonly property bool scanning: scanCategory !== ""
  readonly property bool scanningDestination: !!destinationKey &&
    (scanCategory === destinationKey || (!!pageRequest && pageRequest.key === destinationKey))
  property real now: Date.now()
  property int requestSerial: 0
  property string scanRequestId: ""
  property string cleanRequestId: ""
  readonly property var freshScans: {
    var fresh = {}
    Dashboard.scanOrder.forEach(function(key) {
      var result = root.scans[key]
      if (result && root.now - result.scannedAt < root.maximumScanAge &&
          !root.scanErrors[key] && root.scanCategory !== key &&
          (!root.pageRequest || root.pageRequest.key !== key)) fresh[key] = result
    })
    return fresh
  }
  readonly property var currentScan: freshScans[destinationKey] || null
  readonly property var currentItems: currentScan ? currentScan.items : []
  readonly property string scanError: scanErrors[destinationKey] || ""
  readonly property string policyReason: currentScan ? currentScan.reason_code : ""
  readonly property var visibleUsage: currentScan ? currentScan.visible_usage_bytes : null
  property var selectedPaths: []
  readonly property var selectedItems: currentItems.filter(function(item) {
    return item.eligibility === "eligible" && root.selectedPaths.indexOf(item.path) !== -1
  })
  readonly property real selectedSize: Dashboard.eligibleBytes(selectedItems)
  readonly property bool scanStale: !!scans[destinationKey] && now - scans[destinationKey].scannedAt >= maximumScanAge
  readonly property bool reviewExpired: !!review && now - review.scannedAt >= maximumScanAge
  readonly property bool canReview: !!destination && !scanningDestination
    && !cleaning && !cleanProcess.running && !scanError && !scanStale
    && (policyTab ? !!currentScan && (developmentPreview || currentScan.policy_ready) : selectedItems.length > 0)
  readonly property var scanCacheKnowledge: scans.cache ? scans.cache.metadata : {}
  readonly property var sharedCacheKnowledge: {
    var local = {}
    try {
      var text = cacheKnowledge.text()
      if (text.length <= 8192) local = Dashboard.validMetadata(JSON.parse(text))
    } catch (error) {
      // A missing or malformed guide does not affect eligibility.
    }
    return Object.assign({}, local, scanCacheKnowledge)
  }

  property var review: null
  readonly property bool confirmOpen: review !== null
  readonly property var reviewItems: review ? review.items : []
  readonly property real reviewSize: review ? review.size : 0
  property bool cleaning: false
  property string confirmError: ""
  property var cleanupResult: null
  property bool showProtected: false
  readonly property var overviewSegments: Dashboard.destinations.map(function(entry, index) {
    return { label: entry.label, size: Dashboard.discovered(entry.key, root.freshScans),
      color: [Commons.Color.accent, Commons.Color.warning, Commons.Color.urgent,
        Qt.tint(Commons.Color.accent, Util.alpha(Commons.Color.popups.text, 0.45)),
        Commons.Color.popups.text, Util.alpha(Commons.Color.popups.text, 0.58)][index] }
  }).filter(function(segment) { return segment.size !== null })
  readonly property real overviewBytes: overviewSegments.reduce(function(sum, segment) {
    return sum + segment.size
  }, 0)
  readonly property string freshness: {
    if (destination) return currentScan ? scanAgeText(currentScan.scannedAt)
      : scanStale ? "Scan expired · refreshing" : ""
    var times = Object.keys(freshScans).map(function(key) { return root.freshScans[key].scannedAt })
    return times.length ? "Oldest result · " + scanAgeText(Math.min.apply(null, times)) : ""
  }

  function scanAgeText(scannedAt) {
    var minutes = Math.floor(Math.max(0, now - scannedAt) / 60000)
    return minutes === 0 ? "Scanned just now" : "Scanned " + minutes + " min ago"
      + (minutes >= 5 ? " · refresh before cleanup" : "")
  }

  function open() { popupOpen = true }
  function close() {
    if (cleaning) return
    review = null
    popupOpen = false
  }
  function toggle() { if (popupOpen) close(); else open() }

  function openDestination(key) {
    now = Date.now()
    if (cleaning || confirmOpen || !Dashboard.destination(key)) return
    if (categoryPending(key)) {
      maybeScan()
      return
    }
    destinationKey = key
    selectedPaths = []
    cleanupResult = null
    showProtected = false
    inspectGuide.expanded = false
    inspectGuide.topicKey = inspectGuide.keys[0]
    inspection.contentY = 0
    Qt.callLater(navBack.forceActiveFocus)
  }

  function showOverview() {
    if (cleaning || confirmOpen) return
    destinationKey = ""
    cleanupResult = null
    selectedPaths = []
    maybeScan()
    Qt.callLater(dashboard.forceActiveFocus)
  }

  function goBack() {
    if (cleaning) return
    if (confirmOpen) cancelConfirmation()
    else if (cleanupResult) {
      cleanupResult = null
      Qt.callLater(navBack.forceActiveFocus)
    }
    else if (destination) showOverview()
    else close()
  }

  function toggleSelection(path) {
    if (policyTab || !destination || scanningDestination || scanStale || cleaning || confirmOpen || cleanupResult
        || !currentItems.some(function(item) { return item.path === path && item.eligibility === "eligible" }))
      return
    selectedPaths = selectedPaths.indexOf(path) === -1 ? selectedPaths.concat(path)
      : selectedPaths.filter(function(selected) { return selected !== path })
  }

  function categoryPending(key) {
    return scanCategory === key || (!!pageRequest && pageRequest.key === key)
      || (!freshScans[key] && !scanErrors[key])
  }

  function maybeScan() {
    if (!popupOpen || scanning || scanProcess.running || cleaning || cleanProcess.running || confirmOpen) return
    if (pageRequest) {
      var request = pageRequest
      startScan(request.key, request.page)
      pageRequest = null
      return
    }
    var key = [destinationKey].concat(Dashboard.scanOrder).find(function(id) {
      return id && !root.freshScans[id] && !root.scanErrors[id]
    })
    if (key) startScan(key, scans[key] ? scans[key].page : 0)
  }

  function startScan(key, page) {
    if (scanning || scanProcess.running) return
    var category = Dashboard.destination(key).category
    scanCategory = key
    scanRequestId = "scan-" + (++requestSerial)
    var command = ["/usr/bin/timeout", "-k", "2", "75", "/usr/bin/bash", "-p",
      backendPath, "scan", category, "v1", scanRequestId]
    if (category === "trash" || category === "cache") command.push(String(page || 0))
    if (category === "cache") command.push(key === "cache" ? "user" : key)
    scanProcess.command = command
    scanLaunchTimeout.start()
    scanProcess.running = true
  }

  function changePage(offset) {
    if (!currentScan || scanningDestination || cleaning || confirmOpen) return
    var page = currentScan.page + offset
    if (page < 0 || (offset > 0 && !currentScan.hasMore)) return
    selectedPaths = []
    inspection.contentY = 0
    pageRequest = { key: destinationKey, page: page }
    maybeScan()
  }

  function refresh() {
    if (scanning || cleaning || confirmOpen) return
    if (!destination) {
      scans = {}
      scanErrors = {}
    } else {
      invalidate(destinationKey)
    }
    selectedPaths = []
    maybeScan()
  }

  function invalidate(category) {
    var next = Object.assign({}, scans)
    var errors = Object.assign({}, scanErrors)
    delete next[category]
    delete errors[category]
    scans = next
    scanErrors = errors
  }

  function readScan(category, raw) {
    var parsed = JSON.parse(raw)
    var policy = category === "pacman" || category === "journal"
    if (!parsed || parsed.category !== category || !Array.isArray(parsed.items)
        || parsed.items.length > maxReviewedItems || parsed.protocol_version !== 1
        || parsed.request_id !== scanRequestId || parsed.operation !== "scan" || parsed.completeness !== "complete"
        || (policy && (parsed.mode !== "policy" || typeof parsed.policy_ready !== "boolean"
          || !Number.isSafeInteger(parsed.candidate_count) || parsed.candidate_count < parsed.items.length
          || !(parsed.visible_usage_bytes === null || (Number.isSafeInteger(parsed.visible_usage_bytes)
            && parsed.visible_usage_bytes >= 0)))))
      throw new Error("Invalid scan")
    var items = []
    var seen = Object.create(null)
    for (var i = 0; i < parsed.items.length; i++) {
      var item = parsed.items[i]
      if (!item || typeof item.path !== "string" || item.path.length > 4096) continue
      if (seen[item.path]) throw new Error("Duplicate review entry")
      seen[item.path] = true
      if (!policy && item.eligibility === "eligible"
          && (!item.path.startsWith("/") || !Number.isSafeInteger(item.size) || item.size < 0
            || typeof item.ino !== "string" || !/^[1-9][0-9]{0,19}$/.test(item.ino)
            || typeof item.tree !== "string" || !/^[0-9a-f]{64}$/.test(item.tree)
            || (category === "cache" && Knowledge.cacheTopicKeys(item.cache_type)[0] === "unknown")))
        throw new Error("Invalid reviewed entry")
      items.push(Object.freeze({
        path: item.path, size: Number.isSafeInteger(item.size) && item.size >= 0 ? item.size : null,
        ino: item.ino, tree: item.tree, eligibility: item.eligibility, reason: item.reason_code,
        cacheType: item.cache_type || "", excluded: Dashboard.validBytes(item.excluded_size_bytes)
      }))
    }
    return {
      items: items.sort(function(a, b) { return (b.size || 0) - (a.size || 0) }),
      policy_ready: parsed.policy_ready === true, reason_code: parsed.reason_code || "",
      visible_usage_bytes: policy ? parsed.visible_usage_bytes : null,
      candidate_count: policy ? parsed.candidate_count : 0,
      previewBytes: Dashboard.validBytes(parsed.preview_bytes),
      discovered: Dashboard.validBytes(parsed.discovered_bytes),
      cacheUsage: parsed.cache_usage || null,
      page: Number.isSafeInteger(parsed.page) && parsed.page >= 0 ? parsed.page : 0,
      hasMore: parsed.has_more === true,
      unlisted: Number.isSafeInteger(parsed.unlisted_entries) && parsed.unlisted_entries > 0 ? parsed.unlisted_entries : 0,
      metadata: category === "cache" ? Dashboard.validMetadata(parsed.cache_registry) : {},
      scannedAt: Date.now()
    }
  }

  function handleScan(exitCode, raw) {
    if (!scanCategory) return
    var key = scanCategory
    var category = Dashboard.destination(key).category
    now = Date.now()
    if (exitCode === 0) {
      try {
        var next = Object.assign({}, scans)
        next[key] = readScan(category, raw)
        scans = next
      } catch (error) {
        setScanError(key, "Could not verify the scan response.")
      }
    } else {
      var message = exitCode === 124 || exitCode === 137 ? "The scan timed out. Use Refresh to retry."
        : "The scan could not be completed."
      try {
        var refusal = JSON.parse(raw)
        if (refusal.protocol_version === 1 && refusal.request_id === scanRequestId
            && refusal.category === category && refusal.operation === "scan"
            && refusal.completeness === "unavailable")
          message = Knowledge.reason(refusal.reason_code)
      } catch (error) {
        // A missing response does not establish a result.
      }
      setScanError(key, message)
    }
    scanCategory = ""
    if (popupOpen) Qt.callLater(maybeScan)
  }

  function setScanError(category, message) {
    var errors = Object.assign({}, scanErrors)
    errors[category] = message
    scanErrors = errors
  }

  function summaryFor(key) {
    var discovered = Dashboard.discovered(key, freshScans)
    if (discovered !== null) return Dashboard.bytes(discovered)
    var result = freshScans[key]
    if (!result) return scanErrors[key] ? "Unavailable" : scanCategory === key ? "Scanning…" : "Pending"
    return "Unavailable"
  }

  function statusFor(key) {
    var entry = Dashboard.destination(key)
    if (!entry) return ""
    var result = freshScans[key]
    if (!result) return entry.subtitle
    if (key === "journal") return result.policy_ready
      ? "50 MiB archive policy · active logs kept" : "Journal cleanup unavailable"
    if (key === "pacman") {
      if (result.reason_code === "no_candidates") return "No older archives qualify · archives kept"
      if (result.candidate_count > 0) {
        var amount = result.previewBytes === null ? result.candidate_count + " entries"
          : Dashboard.bytes(result.previewBytes)
        return amount + " in policy preview" + (result.policy_ready ? "" : " · preview only")
      }
      return "Policy preview unavailable"
    }
    var page = Dashboard.pageStorage(result)
    return Dashboard.bytes(page.eligible) + (page.unreviewed ? " verified on this page · other entries unreviewed"
      : " verified eligible")
      + (page.protectedBytes > 0 ? " · " + Dashboard.bytes(page.protectedBytes) + " protected" : "")
      + (page.unavailable ? " · some estimates unavailable" : "")
  }

  function openConfirmation() {
    now = Date.now()
    if (!canReview || confirmOpen || cleanupResult) return
    confirmError = ""
    review = Object.freeze({
      category: categoryKey, destination: destinationKey, size: policyTab ? 0 : selectedSize,
      scannedAt: currentScan.scannedAt,
      items: Object.freeze(policyTab ? [] : selectedItems.slice())
    })
    Qt.callLater(reviewScreen.forceActiveFocus)
  }

  function cancelConfirmation() {
    if (cleaning) return
    review = null
    maybeScan()
    Qt.callLater(reviewButton.forceActiveFocus)
  }

  function confirmCleanup() {
    if (developmentPreview) return
    now = Date.now()
    if (scanning || scanProcess.running || cleaning || cleanProcess.running ||
        !review || review.destination !== destinationKey || reviewExpired) return
    cleanRequestId = "clean-" + (++requestSerial)
    var args = ["bash", backendPath, "clean", review.category, "v1", cleanRequestId]
    if (review.category === "trash" || review.category === "cache") {
      if (review.items.length < 1 || review.items.length > maxReviewedItems) return
      for (var i = 0; i < review.items.length; i++) {
        var item = review.items[i]
        args.push(item.path, String(item.size), item.ino, item.tree)
      }
      var commandBytes = args.reduce(function(total, arg) {
        return total + encodeURIComponent(arg).replace(/%[0-9A-F]{2}/g, "x").length + 1
      }, 0)
      if (commandBytes > maxCleanupCommandBytes) {
        confirmError = "This review is too large to clean in one step. Nothing was changed."
        return
      }
    }
    cleaning = true
    confirmError = ""
    cleanProcess.command = args
    cleanLaunchTimeout.start()
    cleanProcess.running = true
  }

  function readOutcome(category, exitCode, raw, items) {
    if (raw.length > 65536) throw new Error("Oversized outcome")
    var result = JSON.parse(raw)
    if (!result || result.protocol_version !== 1 || result.request_id !== cleanRequestId
        || result.category !== category || result.operation !== "clean")
      throw new Error("Mismatched outcome")
    if (category === "pacman" || category === "journal") {
      if (result.mode !== "policy" || result.measured_delta_bytes !== null)
        throw new Error("Invalid policy outcome")
      if (exitCode !== 0 && result.status === "refused")
        return { status: "refused", message: Knowledge.reason(result.reason_code) }
      if (exitCode === 0 && result.status === "skipped" && result.reason_code === "no_candidates")
        return { status: "skipped", message: Knowledge.reason(result.reason_code) }
      if (exitCode !== 0 || result.status !== "completed") throw new Error("Unconfirmed policy")
      var message = "The native policy finished."
      if (category === "journal" && Number.isSafeInteger(result.visible_before_bytes)
          && Number.isSafeInteger(result.visible_after_bytes) && result.visible_before_bytes >= 0
          && result.visible_after_bytes >= 0)
        message += " Visible usage: " + Dashboard.bytes(result.visible_before_bytes)
          + " → " + Dashboard.bytes(result.visible_after_bytes) + "."
      return { status: "completed", message: message }
    }
    if (!result.counts || !Array.isArray(result.outcomes) || result.outcomes.length > items.length)
      throw new Error("Invalid filesystem outcome")
    var counts = { removed: 0, skipped: 0, partial: 0, failed: 0, uncertain: 0 }
    var details = []
    var removed = []
    for (var i = 0; i < result.outcomes.length; i++) {
      var outcome = result.outcomes[i]
      if (!outcome || outcome.index !== i || !Object.prototype.hasOwnProperty.call(counts, outcome.status)
          || typeof outcome.reason_code !== "string" || !/^[a-z_]+$/.test(outcome.reason_code))
        throw new Error("Invalid row outcome")
      counts[outcome.status]++
      if (outcome.status === "removed")
        removed.push(Dashboard.itemTitle(items[i], category === "cache"))
      else
        details.push(Dashboard.itemTitle(items[i], category === "cache") + " · " + outcome.status
          + ": " + Knowledge.reason(outcome.reason_code))
    }
    for (var key in counts) {
      if (counts[key] !== result.counts[key]) throw new Error("Invalid outcome count")
    }
    if (result.outcomes.length === 0 && exitCode !== 0 && (result.status === "refused" || result.status === "failed")
        && typeof result.reason_code === "string" && /^[a-z_]+$/.test(result.reason_code)
        && result.reason_code !== "none")
      return { status: result.status, message: Knowledge.reason(result.reason_code) }
    var expected = counts.uncertain ? "uncertain" : counts.removed === items.length ? "removed"
      : counts.removed || counts.partial ? "partial" : counts.failed ? "failed" : "skipped"
    if (exitCode !== 0 || result.outcomes.length !== items.length || result.status !== expected)
      throw new Error("Incomplete outcome")
    var bytes = Number.isSafeInteger(result.estimated_removed_bytes) && result.estimated_removed_bytes >= 0
      ? result.estimated_removed_bytes : null
    return { status: expected, counts: counts, details: details, removed: removed, estimatedBytes: bytes,
      message: category === "cache" ? "Result by selected cache group." : "Result by reviewed Trash entry." }
  }

  function handleClean(exitCode, raw) {
    if (!cleaning || !review) return
    var category = review.category
    var key = review.destination
    try {
      cleanupResult = readOutcome(category, exitCode, raw, review.items)
    } catch (error) {
      cleanupResult = { status: "uncertain", message: "Could not verify what changed. Review Cleaner is refreshing the listing." }
    }
    cleaning = false
    review = null
    selectedPaths = []
    invalidate(key)
    // The User Cache result carries the discovered size of all cache folders.
    if (category === "cache" && key !== "cache") invalidate("cache")
    maybeScan()
    Qt.callLater(resultBack.forceActiveFocus)
  }

  onPopupOpenChanged: {
    if (!popupOpen) return
    now = Date.now()
    showOverview()
  }

  Timer {
    interval: 10000
    repeat: true
    running: root.popupOpen
    onTriggered: {
      root.now = Date.now()
      if (root.scanStale) root.selectedPaths = []
      root.maybeScan()
    }
  }

  FileView {
    id: cacheKnowledge
    path: Qt.resolvedUrl("scripts/cache-knowledge.json").toString()
    blockLoading: true
    printErrors: false
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰃢"
    tooltipText: root.developmentPreview ? "Review Cleaner · Development preview" : "Review Cleaner"
    active: root.popupOpen
    onPressed: root.toggle()
  }

  Process {
    id: scanProcess
    objectName: "scanProcess"
    stdout: StdioCollector { id: scanOut; waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onStarted: scanLaunchTimeout.stop()
    onRunningChanged: if (!running) Qt.callLater(root.maybeScan)
    onExited: function(exitCode, exitStatus) {
      scanLaunchTimeout.stop()
      root.handleScan(exitStatus === 0 ? exitCode : -1, scanOut.text)
    }
  }
  Timer {
    id: scanLaunchTimeout
    interval: 5000
    onTriggered: {
      root.handleScan(-1, "")
      scanProcess.running = false
    }
  }
  Process {
    id: cleanProcess
    stdout: StdioCollector { id: cleanOut; waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onStarted: cleanLaunchTimeout.stop()
    onRunningChanged: if (!running) Qt.callLater(root.maybeScan)
    onExited: function(exitCode, exitStatus) {
      cleanLaunchTimeout.stop()
      root.handleClean(exitStatus === 0 ? exitCode : -1, cleanOut.text)
    }
  }
  Timer {
    id: cleanLaunchTimeout
    interval: 5000
    onTriggered: {
      root.handleClean(-1, "")
      cleanProcess.running = false
    }
  }

  PopupCard {
    objectName: "reviewCleanerPopup"
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(620))
    contentHeight: popup.cappedContentHeight(Style.space(root.cleanupResult ? 395
      : root.confirmOpen ? 530 : root.destination && !inspectGuide.expanded ? 530 : 585))

    Item {
      anchors.fill: parent
      objectName: "reviewCleanerCard"
      Keys.onEscapePressed: root.goBack()

      Row {
        id: header
        width: parent.width
        spacing: Style.space(8)
        Button {
          id: navBack
          objectName: "dashboardBack"
          visible: !!root.destination
          enabled: !root.cleaning
          text: Commons.I18n.rightToLeft ? "→" : "←"
          Accessible.name: "Go back"
          focusable: true
          bordered: true
          anchors.verticalCenter: parent.verticalCenter
          onClicked: root.goBack()
        }
        Column {
          width: Math.max(0, parent.width - (navBack.visible ? navBack.width + header.spacing : 0)
            - (refreshButton.visible ? refreshButton.width + header.spacing : 0))
          spacing: Style.space(3)
          DashboardText {
            width: parent.width
            text: root.confirmOpen ? (root.developmentPreview ? "Review preview" : "Review your cleanup") : root.cleanupResult ? "Cleanup result"
              : root.destination ? root.destination.label : "Review Cleaner"
            font.pixelSize: Style.font.title
            font.bold: true
          }
          DashboardText {
            width: parent.width
            visible: root.developmentPreview
            objectName: "developmentPreviewLabel"
            text: "Development preview · Cleanup and authorization disabled"
            color: Commons.Color.accent
            font.bold: true
          }
          DashboardText {
            width: parent.width
            text: root.cleaning ? (root.policyTab ? "Running policy · authorization may be required" : "Cleanup is running…")
              : root.scanningDestination ? (root.scanCategory === root.destinationKey ? "Scanning…" : "Waiting to scan…")
              : root.confirmOpen ? root.destination.label
              : root.cleanupResult ? root.destination.label : root.destination ? root.destination.subtitle : "Understand. Review. Clean."
            subdued: true
          }
          DashboardText {
            width: parent.width
            visible: root.freshness !== "" && !root.confirmOpen && !root.cleanupResult
            text: root.freshness
            subdued: true
            font.pixelSize: Style.font.caption
          }
        }
        Button {
          id: refreshButton
          visible: !root.confirmOpen && !root.cleanupResult
          text: "Refresh"
          focusable: true
          enabled: !root.scanning
          anchors.verticalCenter: parent.verticalCenter
          onClicked: root.refresh()
        }
      }

      DashboardViewport {
        id: dashboard
        objectName: "overviewDashboard"
        anchors.top: header.bottom
        anchors.topMargin: Style.space(10)
        anchors.bottom: parent.bottom
        width: parent.width
        visible: !root.destination
        StorageSummary {
          width: parent.width
          metrics: [{
            label: root.overviewSegments.length === Dashboard.destinations.length ? "Total discovered storage" : "Discovered so far",
            value: root.overviewSegments.length ? Dashboard.bytes(root.overviewBytes) : "Unavailable"
          }]
          breakdown: root.overviewSegments
          note: root.overviewSegments.length === Dashboard.destinations.length
            ? "Usage, not space you can reclaim." : "Includes only categories with available totals."
        }
        DashboardText { text: "Cleanup categories"; font.bold: true; font.pixelSize: Style.font.subtitle }
        Column {
          width: parent.width
          Repeater {
            model: Dashboard.destinations
            CategoryRow {
              required property var modelData
              objectName: "destination-" + modelData.key
              width: parent.width
              heading: modelData.label
              summary: root.statusFor(modelData.key)
              symbol: modelData.icon
              value: root.summaryFor(modelData.key)
              loading: root.categoryPending(modelData.key)
              enabled: !loading
              onClicked: root.openDestination(modelData.key)
            }
          }
        }
        PanelSeparator { width: parent.width }
        DashboardText { width: parent.width; text: "Nothing is cleaned without your confirmation."; subdued: true }
      }

      DashboardViewport {
        id: inspection
        objectName: "inspectionList"
        anchors.top: header.bottom
        anchors.topMargin: Style.space(10)
        anchors.bottom: reviewButton.top
        anchors.bottomMargin: Style.space(8)
        width: parent.width
        visible: !!root.destination && !root.confirmOpen && !root.cleanupResult
        StorageSummary {
          width: parent.width
          metrics: root.policyTab ? [root.categoryKey === "journal"
            ? { label: "Visible journal usage", value: Dashboard.bytes(root.visibleUsage) }
            : { label: "Visible package archives", value: Dashboard.bytes(root.visibleUsage) }]
            : [{ label: "Discovered in category", value: Dashboard.bytes(Dashboard.discovered(root.destinationKey, root.freshScans)) },
               { label: "Eligible · this page", value: root.destination ? Dashboard.bytes(Dashboard.estimate(root.destinationKey, root.freshScans)) : "Unavailable" },
               { label: "Selected estimate", value: Dashboard.bytes(root.selectedSize) }]
          note: root.policyTab ? (root.categoryKey === "journal" ? "50 MiB policy · no exact deletion list"
            : "Keep three versions · advisory preview: " + (root.currentScan && root.policyReason !== "unsupported_configuration"
              ? root.currentScan.candidate_count + " entries · " + Dashboard.bytes(root.currentScan.previewBytes) : "Unavailable"))
            : root.currentScan ? root.statusFor(root.destinationKey) : ""
        }
        DashboardText {
          width: parent.width
          visible: root.categoryKey === "pacman" && !!root.currentScan && root.currentScan.previewBytes !== null &&
            root.visibleUsage !== null && root.visibleUsage >= root.currentScan.previewBytes
          text: visible ? Dashboard.bytes(root.visibleUsage - root.currentScan.previewBytes)
            + " kept under the current policy preview." : ""
          subdued: true
        }
        Row {
          width: parent.width
          spacing: Style.space(8)
          visible: !root.policyTab && !!root.currentScan
            && (root.currentScan.page > 0 || root.currentScan.hasMore)
          Button { text: "Previous"; enabled: !!root.currentScan && root.currentScan.page > 0
            focusable: true; bordered: true; onClicked: root.changePage(-1) }
          DashboardText { text: root.currentScan ? "Page " + (root.currentScan.page + 1) : "" }
          Button { text: "Next"; enabled: !!root.currentScan && root.currentScan.hasMore
            focusable: true; bordered: true; onClicked: root.changePage(1) }
        }
        DashboardText {
          width: parent.width
          visible: !root.policyTab && !!root.currentScan && root.currentScan.unlisted > 0
          text: root.currentScan ? root.currentScan.unlisted + (root.currentScan.unlisted === 1
            ? " entry could not be displayed safely." : " entries could not be displayed safely.") : ""
        }
        Button {
          text: "Select eligible on this page"
          visible: !root.policyTab && !!root.currentScan
            && root.currentItems.filter(function(item) { return item.eligibility === "eligible" }).length > 1
          enabled: !!root.currentScan
          focusable: true
          bordered: true
          onClicked: root.selectedPaths = root.currentItems.filter(function(item) {
            return item.eligibility === "eligible"
          }).map(function(item) { return item.path })
        }
        DashboardText {
          width: parent.width
          visible: text !== ""
          text: root.scanError || (root.policyReason ? Knowledge.reason(root.policyReason) : "")
          color: root.scanError || (root.policyReason && root.policyReason !== "ready")
            ? Commons.Color.warning : Commons.Color.popups.text
        }
        KnowledgePanel {
          id: inspectGuide
          objectName: "inspectionKnowledgePanel"
          width: parent.width
          metadata: root.sharedCacheKnowledge
          keys: root.destinationKey === "yay" ? ["yayArchives", "yayLogs"]
            : root.destinationKey === "mise" ? ["mise", "miseTools"]
            : root.destinationKey === "cache" ? ["cache", "thumbnails", "fontconfig", "mesa", "unknown", "protected"]
            : [root.categoryKey || "unknown"]
          statusText: root.policyReason ? Knowledge.reason(root.policyReason) : ""
        }
        Column {
          width: parent.width
          visible: root.categoryKey !== "journal"
          DashboardText { text: root.policyTab ? "Preview entries" : "Available for review"; font.bold: true }
          DashboardText {
            width: parent.width
            visible: !!root.currentScan && !root.currentItems.some(function(item) {
              return root.policyTab || item.eligibility === "eligible"
            })
            text: root.policyTab ? "No preview entries." : "No eligible entries in this category."
            subdued: true
          }
          Repeater {
            model: inspection.visible ? root.currentItems.filter(function(item) {
              return root.policyTab || item.eligibility === "eligible"
            }) : []
            CandidateRow {
              required property var modelData
              objectName: "candidate-" + modelData.path.split("/").pop()
              width: parent.width
              entry: modelData
              cache: root.categoryKey === "cache"
              selectable: !root.policyTab
              selectionEnabled: !!root.currentScan
              checked: root.selectedPaths.indexOf(modelData.path) !== -1
              advisory: root.policyTab
              showPath: !cache
              description: cache ? (root.sharedCacheKnowledge[modelData.cacheType] || {}).contents || modelData.path : ""
              onToggled: root.toggleSelection(modelData.path)
            }
          }
        }
        CategoryRow {
          width: parent.width
          visible: !root.policyTab
          heading: "Protected and inspect-only data (" + root.currentItems.filter(function(item) {
            return item.eligibility !== "eligible"
          }).length + ")"
          summary: root.categoryKey === "trash" ? "Blocked entries are left in Trash"
            : root.destinationKey === "mise" ? "Installed tools and unsupported cache data"
            : root.destinationKey === "yay" ? "Sources, local edits, and unverified output"
            : "Unknown caches, Omarchy and Quickshell"
          symbol: "󰒘"
          onClicked: root.showProtected = !root.showProtected
        }
        Column {
          width: parent.width
          visible: root.showProtected && !root.policyTab
          DashboardText {
            width: parent.width
            text: root.destinationKey === "mise" ? Knowledge.topic("miseTools", {}).eligibility
              : root.destinationKey === "cache" ? Knowledge.topic("protected", {}).paths
              : "Only entries that pass review are offered for cleanup."
            subdued: true
          }
          Repeater {
            model: inspection.visible && root.showProtected
              ? root.currentItems.filter(function(item) { return item.eligibility !== "eligible" }) : []
            CandidateRow {
              required property var modelData
              width: parent.width
              entry: modelData
              description: Knowledge.reason(modelData.reason)
            }
          }
        }
      }

      Button {
        id: reviewButton
        objectName: "reviewSelectionButton"
        anchors.bottom: parent.bottom
        width: parent.width
        visible: inspection.visible
        text: {
          if (root.categoryKey === "pacman" && !root.developmentPreview) {
            if (root.policyReason === "helper_unavailable") return "Optional Pacman helper required"
            if (root.policyReason === "no_candidates") return "No older archives to review"
            if (root.policyReason === "unsupported_configuration") return "Pacman cache layout unsupported"
          }
          if (root.policyTab) return "Review policy"
          if (root.categoryKey === "trash")
            return "Review " + root.selectedItems.length + (root.selectedItems.length === 1 ? " selected entry" : " selected entries")
          return "Review " + root.selectedItems.length + (root.selectedItems.length === 1 ? " selected group" : " selected groups")
        }
        bordered: true
        focusable: true
        foreground: Commons.Color.accent
        background: Util.alpha(Commons.Color.accent, 0.12)
        enabled: root.canReview
        onClicked: root.openConfirmation()
      }

      Loader {
        id: reviewScreen
        objectName: "reviewScreen"
        active: root.confirmOpen
        focus: active
        anchors.top: header.bottom
        anchors.topMargin: Style.space(10)
        anchors.bottom: parent.bottom
        width: parent.width
        sourceComponent: CleanupReview {
          category: root.review ? root.review.category : ""
          entries: root.reviewItems
          estimate: root.reviewSize
          metadata: root.sharedCacheKnowledge
          readOnly: root.developmentPreview
          busy: root.cleaning
          waiting: root.scanning || scanProcess.running
          expired: root.reviewExpired
          error: root.reviewExpired && !root.cleaning ? "This scan is older than five minutes. Go back and refresh." : root.confirmError
          onCancelled: root.cancelConfirmation()
          onConfirmed: root.confirmCleanup()
        }
      }

      DashboardViewport {
        anchors.top: header.bottom
        anchors.topMargin: Style.space(10)
        anchors.bottom: resultBack.top
        anchors.bottomMargin: Style.space(8)
        width: parent.width
        visible: !!root.cleanupResult
        Loader {
          width: parent.width
          active: !!root.cleanupResult
          sourceComponent: CleanupResults {
            objectName: "cleanupResultPanel"
            outcome: root.cleanupResult || {}
          }
        }
      }
      Button {
        id: resultBack
        anchors.bottom: parent.bottom
        width: parent.width
        visible: !!root.cleanupResult
        text: "Back to category"
        bordered: true
        focusable: true
        onClicked: root.goBack()
      }
    }
  }
}
