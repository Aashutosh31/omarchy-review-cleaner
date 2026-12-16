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
  readonly property int maxBulkScanItems: 32768
  readonly property int maxCleanupCommandBytes: 65536
  readonly property real maximumScanAge: 5 * 60 * 1000
  readonly property bool developmentPreview: false
  // Retention choices beyond this range are not accepted by the helper either.
  readonly property var retentionOptions: [1, 2, 3, 4, 5]

  property bool popupOpen: false
  readonly property bool opened: popupOpen
  property string destinationKey: ""
  readonly property var destination: Dashboard.destination(destinationKey)
  readonly property string categoryKey: destination ? destination.category : ""
  readonly property bool policyTab: categoryKey === "pacman" || categoryKey === "journal"
  property var scans: ({})
  property var scanErrors: ({})
  property string scanCategory: ""
  property var scanRetry: null
  property int scanAttempt: 0
  property var pageRequest: null
  property int scanPage: 0
  property bool scanBulk: false
  // The requested Pacman retention. Three versions is the recommended default.
  property int retentionKeep: 3
  property var bulkSelection: null
  property string listingNotice: ""
  property int visibleLimit: 48
  property var expandedGroups: ({})
  readonly property bool scanning: scanCategory !== "" || !!scanRetry
  readonly property bool scanningDestination: !!destinationKey &&
    (scanCategory === destinationKey || (!!scanRetry && scanRetry.key === destinationKey) ||
      (!!pageRequest && pageRequest.key === destinationKey))
  property real now: Date.now()
  property int requestSerial: 0
  property string scanRequestId: ""
  property string cleanRequestId: ""
  readonly property var freshScans: {
    var fresh = {}
    Dashboard.scanOrder.forEach(function(key) {
      var result = root.scans[key]
      if (result && root.now - result.scannedAt < root.maximumScanAge &&
          !root.scanErrors[key] && (root.scanCategory !== key || root.scanPage > 0)) fresh[key] = result
    })
    return fresh
  }
  readonly property var currentScan: freshScans[destinationKey] || null
  readonly property var currentItems: currentScan ? currentScan.items : []
  readonly property var cacheGroups: categoryKey === "cache" ? Dashboard.cacheGroups(currentItems) : []
  readonly property string scanError: scanErrors[destinationKey] || ""
  readonly property string policyReason: currentScan ? currentScan.reason_code : ""
  readonly property var visibleUsage: currentScan ? currentScan.visible_usage_bytes : null
  property var selectedPaths: []
  readonly property var selectedLookup: {
    var names = Object.create(null)
    selectedPaths.forEach(function(path) { names[path] = true })
    return names
  }
  readonly property var selectedItems: currentItems.filter(function(item) {
    return item.eligibility === "eligible" && root.selectedLookup[item.path]
  })
  readonly property real selectedSize: Dashboard.eligibleBytes(selectedItems)
  readonly property bool scanStale: !!scans[destinationKey] && now - scans[destinationKey].scannedAt >= maximumScanAge
  readonly property bool reviewExpired: !!review && now - review.scannedAt >= maximumScanAge
  readonly property bool canReview: !!destination && !!currentScan && !bulkSelection && !scanningDestination
    && !cleaning && !cleanProcess.running && !scanError && !scanStale && !listingNotice
    && (policyTab ? !!currentScan && currentScan.retentionKeep === (categoryKey === "pacman" ? retentionKeep : 0)
      && (developmentPreview || currentScan.policy_ready) : selectedItems.length > 0)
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
  property int cleanOffset: 0
  property var cleanBatch: []
  property var cleanAggregate: null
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
    if (!cleaning) {
      review = null
      bulkSelection = null
      pageRequest = null
    }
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
    listingNotice = ""
    visibleLimit = 48
    expandedGroups = {}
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
    bulkSelection = null
    pageRequest = null
    listingNotice = ""
    cleanupResult = null
    selectedPaths = []
    maybeScan()
    Qt.callLater(dashboard.forceActiveFocus)
  }

  function goBack() {
    if (cleaning) close()
    else if (confirmOpen) cancelConfirmation()
    else if (cleanupResult) {
      cleanupResult = null
      Qt.callLater(navBack.forceActiveFocus)
    }
    else if (destination) showOverview()
    else close()
  }

  function toggleSelection(path) {
    if (policyTab || !destination || bulkSelection || !currentScan || scanStale || cleaning || confirmOpen || cleanupResult
        || !currentItems.some(function(item) { return item.path === path && item.eligibility === "eligible" }))
      return
    selectedPaths = selectedPaths.indexOf(path) === -1 ? selectedPaths.concat(path)
      : selectedPaths.filter(function(selected) { return selected !== path })
  }

  function categoryPending(key) {
    return scanCategory === key || (!!scanRetry && scanRetry.key === key) || (!!pageRequest && pageRequest.key === key)
      || (!freshScans[key] && !scanErrors[key])
  }

  function maybeScan() {
    if (!popupOpen || scanning || scanProcess.running || cleaning || cleanProcess.running || confirmOpen) return
    if (pageRequest) {
      var request = pageRequest
      startScan(request.key, request.page, 0, request.bulk)
      pageRequest = null
      return
    }
    var key = [destinationKey].concat(Dashboard.scanOrder).find(function(id) {
      return id && !root.freshScans[id] && !root.scanErrors[id]
    })
    if (key) startScan(key, 0)
  }

  function startScan(key, page, attempt, bulk) {
    if (scanning || scanProcess.running) return
    var category = Dashboard.destination(key).category
    scanPage = page || 0
    scanBulk = !!bulk || (category === "cache" && scanPage === 0)
    scanAttempt = attempt || 0
    scanCategory = key
    scanRequestId = "scan-" + (++requestSerial)
    var command = ["/usr/bin/timeout", "-k", "2", "75", "/usr/bin/bash", "-p",
      backendPath, "scan", category, "v1", scanRequestId]
    if (category === "trash" || category === "cache") command.push(String(page || 0))
    if (category === "cache") command.push(key === "cache" ? "user" : key)
    if (scanBulk) command.push("all")
    if (category === "pacman") command.push(String(retentionKeep))
    scanProcess.command = command
    scanLaunchTimeout.start()
    scanProcess.running = true
  }

  function selectRetention(value) {
    if (value === retentionKeep || retentionOptions.indexOf(value) === -1 ||
        scanningDestination || cleaning || confirmOpen || cleanupResult) return
    retentionKeep = value
    // The preview is only meaningful for the chosen policy, so discard the old
    // count and rescan before the review can be opened.
    invalidate("pacman")
    selectedPaths = []
    maybeScan()
  }

  function requestMore() {
    if (!currentScan || !currentScan.hasMore || scanningDestination || listingNotice ||
        cleaning || confirmOpen || cleanupResult) return
    pageRequest = { key: destinationKey, page: currentScan.page + 1, bulk: !!bulkSelection }
    maybeScan()
  }

  function loadNearBottom() {
    if (!inspection.visible || policyTab || !currentScan || bulkSelection ||
        inspection.contentY + inspection.height < inspection.contentHeight - 100) return
    var moreRows = categoryKey === "cache"
      ? cacheGroups.length > visibleLimit || cacheGroups.some(function(group) {
        return root.expandedGroups[group.key] && group.items.length > root.visibleLimit
      })
      : currentItems.filter(function(item) { return item.eligibility === "eligible" }).length > visibleLimit
    if (showProtected && currentItems.filter(function(item) {
      return item.eligibility !== "eligible"
    }).length > visibleLimit) moreRows = true
    if (moreRows) {
      var y = inspection.contentY
      visibleLimit += 32
      restoreListingPosition(destinationKey, y)
    }
    else requestMore()
  }

  function restoreListingPosition(key, y) {
    Qt.callLater(function() {
      if (key === root.destinationKey && inspection.visible)
        inspection.contentY = Math.min(y, Math.max(0, inspection.contentHeight - inspection.height))
    })
  }

  function selectAll(group) {
    if (!currentScan || listingNotice || bulkSelection || cleaning || confirmOpen) return
    bulkSelection = { key: destinationKey, group: group }
    finishDiscovery()
  }

  function finishDiscovery() {
    if (!bulkSelection || bulkSelection.key !== destinationKey || !currentScan) return
    var group = bulkSelection.group
    var wanted = currentItems.filter(function(item) {
      return item.eligibility === "eligible" && (!group || item.group === group)
    })
    var existing = group ? selectedPaths.slice() : []
    wanted.forEach(function(item) {
      if (!group || !selectedLookup[item.path]) existing.push(item.path)
    })
    selectedPaths = existing
    if (currentScan.hasMore) requestMore()
    else bulkSelection = null
  }

  function deselectAll() {
    if (bulkSelection && pageRequest && pageRequest.key === bulkSelection.key) pageRequest = null
    bulkSelection = null
    selectedPaths = []
  }

  function toggleGroup(group) {
    if (group.items.length && currentScan && !currentScan.hasMore &&
        group.items.every(function(item) { return !!root.selectedLookup[item.path] })) {
      selectedPaths = selectedItems.filter(function(item) {
        return item.group !== group.key
      }).map(function(item) { return item.path })
    } else {
      selectAll(group.key)
    }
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
    bulkSelection = null
    pageRequest = null
    listingNotice = ""
    visibleLimit = 48
    inspection.contentY = 0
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
        || parsed.items.length > (scanBulk ? maxBulkScanItems : maxReviewedItems) || parsed.protocol_version !== 1
        || parsed.request_id !== scanRequestId || parsed.operation !== "scan" || parsed.completeness !== "complete"
        || (policy && (parsed.mode !== "policy" || typeof parsed.policy_ready !== "boolean"
          || !Number.isSafeInteger(parsed.candidate_count) || parsed.candidate_count < parsed.items.length
          || !(parsed.visible_usage_bytes === null || (Number.isSafeInteger(parsed.visible_usage_bytes)
            && parsed.visible_usage_bytes >= 0)))))
      throw new Error("Invalid scan")
    if (category === "pacman" && (retentionOptions.indexOf(parsed.retention_keep) === -1
        || parsed.retention_keep !== retentionKeep))
      throw new Error("Invalid retention policy")
    var items = []
    var seen = Object.create(null)
    function append(item, type, eligibility, reason, excluded, container) {
      if (!item || typeof item.path !== "string" || item.path.length > 4096)
        throw new Error("Invalid path")
      if (seen[item.path]) throw new Error("Duplicate review entry")
      seen[item.path] = true
      if (!policy && eligibility === "eligible"
          && (!item.path.startsWith("/") || !Number.isSafeInteger(item.size) || item.size < 0
            || typeof item.ino !== "string" || !/^[1-9][0-9]{0,19}$/.test(item.ino)
            || typeof item.tree !== "string" || !/^[0-9a-f]{64}$/.test(item.tree)
            || (category === "cache" && Knowledge.cacheTopicKeys(type)[0] === "unknown")))
        throw new Error("Invalid reviewed entry")
      items.push(Object.freeze({
        path: item.path, size: Number.isSafeInteger(item.size) && item.size >= 0 ? item.size : null,
        ino: item.ino, tree: item.tree, eligibility: eligibility, reason: reason,
        cacheType: type, excluded: Dashboard.validBytes(excluded),
        group: Dashboard.cacheGroup(type, container || item.path.substring(0, item.path.lastIndexOf("/")))
      }))
    }
    for (var i = 0; i < parsed.items.length; i++) {
      var item = parsed.items[i]
      if (category === "cache" && item && item.eligibility === "eligible" && item.members !== undefined) {
        if (!Array.isArray(item.members) || !item.members.length || item.members.length > 2048)
          throw new Error("Invalid cache members")
        var sum = 0
        item.members.forEach(function(member, index) {
          if (!member || typeof member.path !== "string" ||
              member.path.substring(0, member.path.lastIndexOf("/")) !== item.path)
            throw new Error("Invalid cache member path")
          append(member, item.cache_type, "eligible", "reviewed",
            index === 0 ? item.excluded_size_bytes : null, item.path)
          sum += member.size
        })
        if (sum !== item.size) throw new Error("Invalid cache selection size")
      } else {
        append(item, item.cache_type || "", item.eligibility, item.reason_code, item.excluded_size_bytes, "")
      }
    }
    return {
      items: items.sort(function(a, b) { return (b.size || 0) - (a.size || 0) }),
      policy_ready: parsed.policy_ready === true, reason_code: parsed.reason_code || "",
      visible_usage_bytes: policy ? parsed.visible_usage_bytes : null,
      candidate_count: policy ? parsed.candidate_count : 0,
      retentionKeep: category === "pacman" ? parsed.retention_keep : 0,
      previewBytes: Dashboard.validBytes(parsed.preview_bytes),
      discovered: Dashboard.validBytes(parsed.discovered_bytes),
      cacheUsage: parsed.cache_usage || null,
      page: Number.isSafeInteger(parsed.page) && parsed.page >= 0 ? parsed.page : 0,
      inventory: typeof parsed.inventory === "string" ? parsed.inventory : "",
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
        var result = readScan(category, raw)
        if (result.page !== scanPage || (scanBulk && result.hasMore)) throw new Error("Mismatched scan batch")
        if (scanPage > 0) {
          var previous = scans[key]
          if (!previous || previous.page + 1 !== scanPage || !result.inventory ||
              result.inventory !== previous.inventory) throw new Error("Listing changed")
          var paths = new Set(previous.items.map(function(item) { return item.path }))
          if (result.items.some(function(item) { return paths.has(item.path) }))
            throw new Error("Repeated scan entries")
          result.items = previous.items.concat(result.items)
          result.scannedAt = previous.scannedAt
          result.unlisted += previous.unlisted
          if (scanBulk) {
            result.discovered = previous.discovered
            result.cacheUsage = previous.cacheUsage
          }
        }
        next[key] = result
        var y = inspection.contentY
        scans = next
        if (scanPage > 0 && key === destinationKey) restoreListingPosition(key, y)
      } catch (error) {
        scanFailed(key, scanPage > 0 ? "The listing changed or could not be loaded. Refresh to review it again."
          : "Could not verify the scan response.")
      }
    } else {
      var message = exitCode === 124 || exitCode === 137 ? "The scan timed out. Use Refresh to retry."
        : "The scan could not be completed."
      var reason = ""
      try {
        var refusal = JSON.parse(raw)
        if (refusal.protocol_version === 1 && refusal.request_id === scanRequestId
            && refusal.category === category && refusal.operation === "scan"
            && refusal.completeness === "unavailable") {
          reason = refusal.reason_code
          message = Knowledge.reason(reason)
        }
      } catch (error) {
        // A missing response does not establish a result.
      }
      var retryable = reason === "root_changed" || reason === "enumeration_failed"
        || reason === "operation_busy" || reason === "scratch_unavailable" || reason === "lock_unavailable"
      if (retryable && scanAttempt < 3 && popupOpen && !cleaning) {
        scanRetry = { key: key, page: scanPage, attempt: scanAttempt + 1, bulk: scanBulk }
        scanCategory = ""
        retryScanTimer.interval = 250 * (scanAttempt + 1)
        retryScanTimer.restart()
        return
      }
      scanFailed(key, message)
    }
    scanCategory = ""
    if (popupOpen) Qt.callLater(function() {
      finishDiscovery()
      maybeScan()
      if (inspection.contentY > 0) loadNearBottom()
    })
  }

  function scanFailed(key, message) {
    if (scanPage > 0 && key === destinationKey) {
      listingNotice = message
      bulkSelection = null
    } else if (scanPage === 0) setScanError(key, message)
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
      if (result.reason_code === "helper_outdated") return "Update the helper to change retention"
      if (result.reason_code === "no_candidates") return "No older archives qualify · archives kept"
      if (result.candidate_count > 0) {
        var amount = result.previewBytes === null ? result.candidate_count + " entries"
          : Dashboard.bytes(result.previewBytes)
        return amount + " in policy preview · keep " + result.retentionKeep
          + (result.policy_ready ? "" : " · preview only")
      }
      return "Policy preview unavailable"
    }
    var page = Dashboard.pageStorage(result)
    return Dashboard.bytes(page.eligible) + (page.unreviewed ? " verified so far · other entries unreviewed"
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
      retention: categoryKey === "pacman" ? retentionKeep : 0,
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
    if (!policyTab && !review.items.length) return
    // The policy preview and the confirmed cleanup must name the same policy.
    if (review.category === "pacman" && review.retention !== retentionKeep) return
    if (review.category === "cache") {
      // Process eligible build logs before their matching package archives.
      var order = review.items.slice().sort(function(left, right) {
        return Number((left.cacheType === "yay" || left.cacheType === "yayOutput") && /\.pkg\.tar\./.test(left.path.split("/").pop()))
          - Number((right.cacheType === "yay" || right.cacheType === "yayOutput") && /\.pkg\.tar\./.test(right.path.split("/").pop()))
      })
      review = Object.freeze(Object.assign({}, review, {items: Object.freeze(order)}))
    }
    cleaning = true
    confirmError = ""
    cleanOffset = 0
    cleanAggregate = null
    startCleanBatch()
  }

  function startCleanBatch() {
    cleanRequestId = "clean-" + (++requestSerial)
    var args = ["bash", backendPath, "clean", review.category, "v1", cleanRequestId]
    if (review.category === "pacman") args.push(String(review.retention))
    var commandBytes = args.join("").length + args.length
    var batch = []
    while (cleanOffset + batch.length < review.items.length && batch.length < maxReviewedItems) {
      var item = review.items[cleanOffset + batch.length]
      var record = [item.path, String(item.size), item.ino, item.tree]
      var bytes = record.reduce(function(total, arg) {
        return total + encodeURIComponent(arg).replace(/%[0-9A-F]{2}/g, "x").length + 1
      }, 0)
      if (commandBytes + bytes > maxCleanupCommandBytes) break
      args = args.concat(record)
      batch.push(item)
      commandBytes += bytes
    }
    if (review.items.length && !batch.length) {
      finishCleanup({status: cleanOffset ? "partial" : "refused", message: "A reviewed path exceeded the command limit."})
      return
    }
    cleanBatch = batch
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
      // Even a refusal must not be attributed to a different retention policy.
      if (category === "pacman" && (!review || result.retention_keep !== review.retention))
        throw new Error("Mismatched retention policy")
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
      message: category === "cache" ? "Result by selected cache entry." : "Result by reviewed Trash entry." }
  }

  function handleClean(exitCode, raw) {
    if (!cleaning || !review) return
    var result
    try {
      result = readOutcome(review.category, exitCode, raw, cleanBatch)
    } catch (error) {
      result = { status: "uncertain", message: "Could not verify what changed in this batch." }
    }
    if (policyTab) { finishCleanup(result); return }
    var aggregate = cleanAggregate || { counts: {removed: 0, skipped: 0, partial: 0, failed: 0, uncertain: 0},
      details: [], removed: [], estimatedBytes: 0 }
    if (result.counts) {
      Object.keys(aggregate.counts).forEach(function(status) {
        aggregate.counts[status] += result.counts[status]
      })
      aggregate.details = aggregate.details.concat(result.details)
      aggregate.removed = aggregate.removed.concat(result.removed)
      aggregate.estimatedBytes += result.estimatedBytes || 0
      cleanOffset += cleanBatch.length
    }
    cleanAggregate = aggregate
    if (result.status === "uncertain" || !result.counts) {
      aggregate.status = result.status === "uncertain" ? "uncertain"
        : aggregate.counts.removed || aggregate.counts.partial ? "partial" : result.status
      aggregate.message = result.message + (cleanOffset < review.items.length
        ? " Remaining batches were not run." : "")
    } else if (cleanOffset < review.items.length) {
      Qt.callLater(startCleanBatch)
      return
    } else {
      aggregate.status = aggregate.counts.removed === review.items.length ? "removed"
        : aggregate.counts.removed || aggregate.counts.partial ? "partial"
        : aggregate.counts.failed ? "failed" : "skipped"
      aggregate.message = cleanOffset > cleanBatch.length ? "Reviewed entries were processed in batches." : result.message
    }
    finishCleanup(aggregate)
  }

  function finishCleanup(result) {
    var category = review.category
    var key = review.destination
    cleanupResult = result
    cleaning = false
    review = null
    cleanBatch = []
    cleanAggregate = null
    selectedPaths = []
    visibleLimit = 48
    invalidate(key)
    // The User Cache result carries the discovered size of all cache folders.
    if (category === "cache" && key !== "cache") invalidate("cache")
    maybeScan()
    if (popupOpen) Qt.callLater(resultBack.forceActiveFocus)
  }

  onPopupOpenChanged: {
    if (!popupOpen) return
    now = Date.now()
    if (cleaning) Qt.callLater(navBack.forceActiveFocus)
    else if (cleanupResult) {
      maybeScan()
      Qt.callLater(resultBack.forceActiveFocus)
    } else showOverview()
  }

  Timer {
    id: retryScanTimer
    interval: 350
    onTriggered: {
      var request = root.scanRetry
      if (!request) return
      if (scanProcess.running) { restart(); return }
      root.scanRetry = null
      if (root.popupOpen && (request.page === 0 || root.destinationKey === request.key))
        root.startScan(request.key, request.page, request.attempt, request.bulk)
      else root.maybeScan()
    }
  }

  Timer {
    interval: 10000
    repeat: true
    running: root.popupOpen
    onTriggered: {
      root.now = Date.now()
      if (root.scanStale) {
        root.selectedPaths = []
        root.bulkSelection = null
        root.pageRequest = null
      }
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
    tooltipText: root.developmentPreview ? "Review Cleaner · Development preview"
      : root.cleaning ? "Review Cleaner · Cleanup running" : "Review Cleaner"
    active: root.popupOpen
    onPressed: root.toggle()
  }

  Rectangle {
    objectName: "cleanupActivity"
    width: Style.space(6)
    height: width
    radius: width / 2
    anchors.right: button.right
    anchors.top: button.top
    anchors.margins: Style.space(3)
    color: Commons.Color.accent
    visible: root.cleaning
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
    objectName: "cleanProcess"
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
          text: root.cleaning ? "Hide" : Commons.I18n.rightToLeft ? "→" : "←"
          Accessible.name: root.cleaning ? "Hide cleanup popup" : "Go back"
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
            text: root.cleaning ? (root.policyTab ? "Running policy · authorization may be required"
                : root.cleanOffset + " of " + root.reviewItems.length + " entries processed")
              : root.confirmOpen ? (root.destination ? root.destination.label : "Cleanup review")
              : root.cleanupResult ? (root.destination ? root.destination.label : "Cleanup result")
              : root.scanningDestination ? (root.scanCategory === root.destinationKey ? "Scanning…" : "Waiting to scan…")
              : root.destination ? root.destination.subtitle : "Understand. Review. Clean."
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
        onMovementEnded: root.loadNearBottom()
        onContentYChanged: if (contentY > 0) root.loadNearBottom()
        onContentHeightChanged: if (visible && contentHeight < height) Qt.callLater(root.loadNearBottom)
        StorageSummary {
          width: parent.width
          metrics: root.policyTab ? [root.categoryKey === "journal"
            ? { label: "Visible journal usage", value: Dashboard.bytes(root.visibleUsage) }
            : { label: "Visible package archives", value: Dashboard.bytes(root.visibleUsage) }]
            : [{ label: "Discovered in category", value: Dashboard.bytes(Dashboard.discovered(root.destinationKey, root.freshScans)) },
               { label: root.currentScan && root.currentScan.hasMore ? "Verified eligible so far" : "Verified eligible",
                 value: root.destination ? Dashboard.bytes(Dashboard.estimate(root.destinationKey, root.freshScans)) : "Unavailable" },
               { label: "Selected estimate", value: Dashboard.bytes(root.selectedSize) }]
          note: root.policyTab ? (root.categoryKey === "journal" ? "50 MiB policy · no exact deletion list"
            : "Keep " + root.retentionKeep + " versions · advisory preview: " + (root.currentScan && root.policyReason !== "unsupported_configuration"
              ? root.currentScan.candidate_count + " entries · " + Dashboard.bytes(root.currentScan.previewBytes) : "Unavailable"))
            : root.currentScan ? root.statusFor(root.destinationKey) : ""
        }
        Column {
          width: parent.width
          spacing: Style.space(4)
          visible: root.categoryKey === "pacman"
          DashboardText {
            width: parent.width
            text: "Versions to keep per package and architecture"
            font.bold: true
          }
          Flow {
            width: parent.width
            spacing: Style.space(4)
            Repeater {
              model: root.retentionOptions
              Button {
                required property int modelData
                objectName: "retentionKeep" + modelData
                text: String(modelData)
                selected: root.retentionKeep === modelData
                enabled: !root.scanningDestination && !root.cleaning && !root.confirmOpen
                focusable: true
                fontSize: Style.font.caption
                onClicked: root.selectRetention(modelData)
              }
            }
          }
          DashboardText {
            width: parent.width
            text: root.retentionKeep === 3
              ? "Three versions is recommended. The helper rechecks this limit before removal."
              : "The helper rechecks the selected limit before removal. Three versions is recommended."
            subdued: true
            font.pixelSize: Style.font.caption
          }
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
          visible: !root.policyTab
          Button {
            objectName: "selectAllEligible"
            text: "Select All Eligible"
            enabled: !!root.currentScan && !root.bulkSelection && !root.listingNotice
              && (root.currentScan.hasMore || root.currentItems.some(function(item) { return item.eligibility === "eligible" }))
            focusable: true; bordered: true; onClicked: root.selectAll("")
          }
          Button {
            text: "Deselect All"
            enabled: root.selectedPaths.length > 0 || !!root.bulkSelection
            focusable: true; bordered: true; onClicked: root.deselectAll()
          }
        }
        DashboardText {
          width: parent.width
          visible: !root.policyTab && (!!root.bulkSelection || !!root.listingNotice || root.scanningDestination)
          text: root.listingNotice || (root.bulkSelection
            ? "Finding all eligible entries… " + root.currentItems.length + " checked so far."
            : "Checking more entries…")
        }
        DashboardText {
          width: parent.width
          visible: !root.policyTab && !!root.currentScan && root.currentScan.unlisted > 0
          text: root.currentScan ? root.currentScan.unlisted + (root.currentScan.unlisted === 1
            ? " entry could not be displayed safely." : " entries could not be displayed safely.") : ""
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
          keys: root.destinationKey === "yay" ? ["yayOutput"]
            : root.destinationKey === "mise" ? ["miseDownloads", "miseTools"]
            : root.destinationKey === "cache" ? ["cache", "application", "fontconfig", "unknown", "protected"]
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
            text: root.policyTab ? "No preview entries." : root.currentScan && root.currentScan.hasMore
              ? "No eligible entries found yet." : "No eligible entries in this category."
            subdued: true
          }
          Repeater {
            model: inspection.visible && root.categoryKey !== "cache" ? root.currentItems.filter(function(item) {
              return root.policyTab || item.eligibility === "eligible"
            }).slice(0, root.visibleLimit) : []
            CandidateRow {
              required property var modelData
              objectName: "candidate-" + modelData.path.split("/").pop()
              width: parent.width
              entry: modelData
              cache: root.categoryKey === "cache"
              selectable: !root.policyTab
              selectionEnabled: !!root.currentScan && !root.bulkSelection
              checked: !!root.selectedLookup[modelData.path]
              advisory: root.policyTab
              showPath: !cache
              description: cache ? (root.sharedCacheKnowledge[modelData.cacheType] || {}).contents || modelData.path : ""
              onToggled: root.toggleSelection(modelData.path)
            }
          }
        }
        Repeater {
          model: inspection.visible ? root.cacheGroups.slice(0, root.visibleLimit) : []
          Column {
            id: cacheSection
            required property var modelData
            width: parent.width
            spacing: Style.space(4)
            readonly property bool expanded: !!root.expandedGroups[modelData.key]
            readonly property int selectedCount: modelData.items.filter(function(item) {
              return !!root.selectedLookup[item.path]
            }).length
            CategoryRow {
              width: parent.width
              objectName: "cacheGroup-" + cacheSection.modelData.key
              heading: cacheSection.modelData.title
              summary: (cacheSection.expanded ? "Hide files" : "Inspect files") + " · "
                + cacheSection.selectedCount + " selected"
              value: Dashboard.bytes(cacheSection.modelData.size)
              onClicked: {
                var groups = Object.assign({}, root.expandedGroups)
                groups[cacheSection.modelData.key] = !cacheSection.expanded
                root.expandedGroups = groups
              }
            }
            Button {
              text: root.currentScan && !root.currentScan.hasMore &&
                cacheSection.selectedCount === cacheSection.modelData.items.length
                ? "Deselect group" : "Select group"
              enabled: !root.bulkSelection && !root.listingNotice
              focusable: true
              bordered: true
              onClicked: root.toggleGroup(cacheSection.modelData)
            }
            Repeater {
              model: cacheSection.expanded ? cacheSection.modelData.items.slice(0, root.visibleLimit) : []
              CandidateRow {
                required property var modelData
                objectName: "candidate-" + modelData.path.split("/").pop()
                width: cacheSection.width
                entry: modelData
                cache: true
                showPath: true
                selectable: true
                selectionEnabled: !root.bulkSelection
                checked: !!root.selectedLookup[modelData.path]
                onToggled: root.toggleSelection(modelData.path)
              }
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
              ? root.currentItems.filter(function(item) { return item.eligibility !== "eligible" }).slice(0, root.visibleLimit) : []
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
            if (root.policyReason === "helper_outdated") return "Update the Pacman helper for this retention"
            if (root.policyReason === "no_candidates") return "No older archives to review"
            if (root.policyReason === "unsupported_configuration") return "Pacman cache layout unsupported"
          }
          if (root.policyTab) return "Review policy"
          return "Review " + root.selectedItems.length + (root.selectedItems.length === 1 ? " selected entry" : " selected entries")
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
          retention: root.review ? root.review.retention : 0
          metadata: root.sharedCacheKnowledge
          readOnly: root.developmentPreview
          busy: root.cleaning
          waiting: root.scanning || scanProcess.running
          expired: root.reviewExpired
          error: root.reviewExpired && !root.cleaning ? "This scan is older than five minutes. Go back and refresh." : root.confirmError
          onCancelled: root.goBack()
          onConfirmed: root.confirmCleanup()
        }
      }

      DashboardViewport {
        id: receipt
        anchors.top: header.bottom
        anchors.topMargin: Style.space(10)
        anchors.bottom: resultBack.top
        anchors.bottomMargin: Style.space(8)
        width: parent.width
        visible: !!root.cleanupResult
        property int visibleEntries: 48
        onVisibleChanged: if (visible) { contentY = 0; visibleEntries = 48 }
        onContentYChanged: {
          if (contentY > 0 && contentY + height >= contentHeight - 100 && root.cleanupResult &&
              visibleEntries < Math.max((root.cleanupResult.removed || []).length, (root.cleanupResult.details || []).length))
            visibleEntries += 48
        }
        Loader {
          width: parent.width
          active: !!root.cleanupResult
          sourceComponent: CleanupResults {
            objectName: "cleanupResultPanel"
            outcome: root.cleanupResult || {}
            visibleEntries: receipt.visibleEntries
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
