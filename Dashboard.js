.pragma library

var destinations = [
  { key: "pacman", category: "pacman", label: "Pacman Cache", subtitle: "Downloaded package archives", icon: "󰏗" },
  { key: "cache", category: "cache", label: "User Cache", subtitle: "Application caches, thumbnails and shaders", icon: "󰉋" },
  { key: "yay", category: "cache", label: "Yay Cache", subtitle: "Built packages and build logs", icon: "󰆧" },
  { key: "mise", category: "cache", label: "Mise Cache", subtitle: "Downloaded archives and tool metadata", icon: "󰅩" },
  { key: "trash", category: "trash", label: "Trash", subtitle: "Previously deleted files", icon: "󰆴" },
  { key: "journal", category: "journal", label: "System Journal", subtitle: "Archived system logs", icon: "󰈙" }
]

var scanOrder = ["trash", "cache", "pacman", "journal", "yay", "mise"]

function destination(key) {
  return destinations.find(function(entry) { return entry.key === key })
}

function eligibleBytes(items) {
  var total = 0
  var seen = Object.create(null)
  for (var i = 0; i < items.length; i++) {
    var item = items[i]
    if (item.eligibility !== "eligible" || !Number.isSafeInteger(item.size) || item.size < 0 || seen[item.path])
      continue
    seen[item.path] = true
    total += item.size
  }
  return total
}

function estimate(key, results) {
  var result = results[key]
  return result ? eligibleBytes(result.items) : null
}

function validBytes(value) {
  return Number.isSafeInteger(value) && value >= 0 ? value : null
}

function discovered(key, results) {
  if (key === "cache" || key === "yay" || key === "mise") {
    var usage = results.cache && results.cache.cacheUsage
    return usage ? validBytes(usage[key]) : null
  }
  var result = results[key]
  if (!result) return null
  return key === "trash" ? result.discovered : result.visible_usage_bytes
}

function pageStorage(result) {
  var protectedBytes = 0
  var unavailable = false
  result.items.forEach(function(item) {
    if (item.eligibility === "eligible") {
      if (item.excluded !== null) protectedBytes += item.excluded
    } else if (item.eligibility === "blocked" || item.size === null) {
      unavailable = true
    } else {
      protectedBytes += item.size
    }
  })
  return { eligible: eligibleBytes(result.items), protectedBytes: protectedBytes,
    unreviewed: result.hasMore || result.unlisted > 0, unavailable: unavailable }
}

function cacheGroup(type, container) {
  return ["yay", "mise", "application", "yayOutput", "miseDownloads"].indexOf(type) !== -1
    ? type + ":" + container : type
}

function cacheGroups(items) {
  var byKey = Object.create(null)
  var groups = []
  items.forEach(function(item) {
    if (item.eligibility !== "eligible") return
    if (!byKey[item.group]) {
      var title = { thumbnails: "Thumbnails", fontconfig: "Fontconfig", mesa: "Mesa shader cache" }[item.group]
        || item.group.split("/").pop()
      if (item.cacheType === "application") title = item.group.split("/.cache/").pop()
      byKey[item.group] = { key: item.group, title: title, items: [], size: 0 }
      groups.push(byKey[item.group])
    }
    var group = byKey[item.group]
    group.items.push(item)
    group.size += item.size
  })
  return groups
}

function bytes(value) {
  if (value === null) return "Unavailable"
  if (value < 1024) return Math.round(value) + " B"
  var units = ["KiB", "MiB", "GiB", "TiB", "PiB"]
  var index = 0
  value /= 1024
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024
    index++
  }
  var decimals = value >= 100 ? 0 : (value >= 10 ? 1 : 2)
  return value.toFixed(decimals) + " " + units[index]
}

function itemTitle(item, cache) {
  var name = item.path.split("/").pop()
  if (!cache) return name
  if (item.cacheType === "application") return "Cache folder: " + name
  if (item.cacheType === "thumbnails") {
    return { normal: "Normal thumbnails", large: "Large thumbnails",
      "x-large": "Extra-large thumbnails", "xx-large": "Largest thumbnails" }[name] || name
  }
  if (item.cacheType === "fontconfig" && name === "fontconfig") return "Fontconfig"
  if (item.cacheType === "mise" && (name === "node" || name === "python"))
    return name === "node" ? "Node.js version lists" : "Python version lists"
  if (item.cacheType === "mesa" && /^[0-9a-f]{2}$/.test(name)) return "Mesa shaders · " + name
  return name
}

function validMetadata(data) {
  var result = {}
  var types = ["thumbnails", "fontconfig", "yay", "mise"]
  var fields = ["label", "contents", "purpose", "consequence", "recovery"]
  if (!data || typeof data !== "object") return result
  for (var i = 0; i < types.length; i++) {
    var entry = data[types[i]]
    if (entry && fields.every(function(field) {
      return typeof entry[field] === "string" && entry[field].length > 0 && entry[field].length <= 400
    })) {
      var copy = {}
      for (var j = 0; j < fields.length; j++) copy[fields[j]] = entry[fields[j]]
      result[types[i]] = copy
    }
  }
  return result
}
