.pragma library

var destinations = [
  { key: "pacman", category: "pacman", label: "Pacman Cache", subtitle: "Downloaded package archives", icon: "󰏗" },
  { key: "cache", category: "cache", label: "User Cache", subtitle: "Thumbnails and font indexes", icon: "󰉋" },
  { key: "yay", category: "cache", label: "Yay Cache", subtitle: "Package archives and rotated logs", icon: "󰆧" },
  { key: "mise", category: "cache", label: "Mise Cache", subtitle: "Stale development metadata", icon: "󰅩" },
  { key: "trash", category: "trash", label: "Trash", subtitle: "Previously deleted files", icon: "󰆴" },
  { key: "journal", category: "journal", label: "System Journal", subtitle: "Archived system logs", icon: "󰈙" }
]

var scanOrder = ["cache", "trash", "pacman", "journal"]
var estimateKeys = ["cache", "yay", "mise", "trash"]

function destination(key) {
  return destinations.find(function(entry) { return entry.key === key })
}

function groupFor(item) {
  if (item.cacheType === "mise" || item.reason === "mise_layout_unsupported") return "mise"
  if (item.cacheType === "yay" || item.reason === "yay_no_candidates") return "yay"
  return "cache"
}

function itemsFor(key, result) {
  if (!result) return []
  return destination(key).category === "cache"
    ? result.items.filter(function(item) { return groupFor(item) === key })
    : result.items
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
  var result = results[destination(key).category]
  return result ? eligibleBytes(itemsFor(key, result)) : null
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
  if (item.cacheType === "thumbnails") {
    return { normal: "Normal thumbnails", large: "Large thumbnails",
      "x-large": "Extra-large thumbnails", "xx-large": "Largest thumbnails" }[name] || name
  }
  if (item.cacheType === "fontconfig") return "Fontconfig"
  if (item.cacheType === "mise") return name === "node" ? "Node.js version lists" : "Python version lists"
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
