.pragma library

// Presentation only. The backend decides what is eligible and what can run.
var modes = {
  policy: "Native cleanup policy",
  trash: "Reviewed Trash entries",
  snapshot: "Reviewed cache files",
  ageSnapshot: "Native age check, reviewed files",
  inspect: "Inspection only"
}

var topics = {
  pacman: {
    label: "Pacman Cache", mode: "policy",
    contents: "Downloaded copies of packages Pacman installs.",
    purpose: "Pacman can reuse these copies without downloading them again.",
    eligibility: "On the standard cache, older archives qualify when the selected number of distinct newer versions for the same package and architecture can be kept. A busy Pacman or an unverifiable cache blocks cleanup.",
    consequence: "Older local copies and their matching signatures may disappear. The software already installed stays in place.",
    protected: "Installed packages, the newest archive versions you keep (three by default) for each affected package and architecture, and custom cache locations.",
    recovery: "An archive can be downloaded again if a repository or archive service still carries that version.",
    approach: "Three versions is the recommended default; keep more only if you rely on offline downgrades. Wait for any update to finish and leave old copies alone if you might need them.",
    paths: "/var/cache/pacman/pkg and /var/lib/pacman; settings from /etc/pacman.conf.",
    execution: "paccache 1.13.1 re-evaluates the chosen retention under the package database lock. Preview paths are advisory; the policy decides at runtime.",
    authorization: "An administrator authorizes the separately installed, root-owned Pacman helper through PolicyKit."
  },
  journal: {
    label: "System Journal", mode: "policy",
    contents: "System and service log messages.",
    purpose: "Logs help you find out what happened when Linux or an application had a problem.",
    eligibility: "Only archived journal files can be removed by the size policy. Review Cleaner does not identify exact files in advance.",
    consequence: "Older log history may disappear, making past problems harder to investigate.",
    protected: "Active journal files remain and can still appear in the visible disk usage.",
    recovery: "Deleted history cannot be regenerated. Any backup or export you already made is separate.",
    approach: "Keep recent logs while troubleshooting. Run the policy only when you no longer need older history.",
    paths: "Systemd journal storage, normally /var/log/journal or /run/log/journal.",
    execution: "journalctl --vacuum-size=50M applies a 50 MiB policy to archived journals. Visible usage may include active files and is not a cleanup estimate or reclaimed-space measurement.",
    authorization: "PolicyKit approval is required to run the fixed journal command."
  },
  trash: {
    label: "Trash", mode: "trash",
    contents: "Files and folders that were moved to the desktop Trash.",
    purpose: "Trash gives you a chance to restore something before it is deleted permanently.",
    eligibility: "Only reviewed entries whose files and Trash records can be verified qualify. Changes may cause an entry to be skipped or only partly removed.",
    consequence: "Removed items are no longer available to restore from Trash.",
    protected: "Files outside this Trash, other users' Trash, and new or changed items. Link targets are kept.",
    recovery: "Restore what you want before cleaning. After permanent deletion, a separate backup is the usual recovery option.",
    approach: "Check the list and restore anything you might need before confirming.",
    paths: "~/.local/share/Trash/files and matching .trashinfo entries under ~/.local/share/Trash/info.",
    execution: "The backend compares the reviewed filesystem snapshot and removes matching entries. A matching Trash record is removed only after its payload is fully removed. Sizes are estimates, not measured reclaimed space."
  },
  cache: {
    label: "User Cache", mode: "snapshot",
    contents: "Files applications keep to avoid repeating work.",
    purpose: "Cached data can make apps start faster or avoid another download.",
    eligibility: "Select individual cache entries or whole disposable cache folders, including browser disk and code caches, thumbnails and shaders.",
    consequence: "Apps may need to fetch data or do work again. Cached pages and downloads may be unavailable offline.",
    protected: "Unknown files, app settings, credentials, protected desktop caches, and installed tools.",
    recovery: "Read the specific cache explanation to see what can be rebuilt and what cannot.",
    approach: "Start with one group you recognize. Leave unverified data alone.",
    paths: "~/.cache; custom cache roots are not eligible here.",
    execution: "The selected files and folders are rechecked against the review before cleanup. The selected size is an estimate."
  },
  application: {
    label: "Application Cache Folders", mode: "snapshot",
    contents: "Disposable browser caches, thumbnails, shaders and Python package download caches.",
    purpose: "Applications reuse these files to avoid downloading or generating them again.",
    eligibility: "A selected folder includes its reviewed contents. App profiles and folders that cannot be safely reviewed are left in place.",
    consequence: "Pages, previews and games may load more slowly. Cached offline content may be unavailable until it is downloaded again.",
    protected: "Browser profiles, logins, preferences, installed apps and data outside the selected folders.",
    recovery: "Applications generally recreate these folders as needed.",
    approach: "Close the affected apps before cleaning. Keep browser caches if you rely on cached content offline.",
    paths: "The exact cache folders are shown in the review.",
    execution: "Checks the selected folder's metadata again and removes only unchanged entries. No cache content is decoded."
  },
  yayOutput: {
    label: "Yay Build Output", mode: "snapshot",
    contents: "Untracked package archives and signatures, plus verified rotated build logs in Yay checkouts.",
    purpose: "Keeping archives makes reinstalling or rolling back faster. Logs help diagnose build failures.",
    eligibility: "Choose which packages to remove, including recent ones. A rotated log qualifies only when the checkout ignores it and a matching build archive verifies its build.",
    consequence: "Reinstalling or rolling back may need another build. Deleted logs cannot be recreated exactly.",
    protected: "Installed packages, tracked files, source trees, active logs and unverified diagnostics.",
    recovery: "Yay can rebuild packages when their sources are still available.",
    approach: "Finish any active build first and keep copies you need offline.",
    paths: "Generated output directly under ~/.cache/yay/<package>.",
    execution: "Rechecks file identity, Git tracking and, for rotated logs, the matching archive and ignore rules before unlinking."
  },
  miseDownloads: {
    label: "Mise Downloads and Metadata", mode: "snapshot",
    contents: "Downloaded tool archives and generated version and registry metadata.",
    purpose: "Local copies speed up reinstalling tools and looking up versions.",
    eligibility: "Select downloads and known metadata without waiting for them to age.",
    consequence: "Mise may need to download archives or refresh metadata again. Keep these caches if you need to work offline.",
    protected: "Installed tools, project settings, task state, and active download bookkeeping.",
    recovery: "Mise fetches fresh copies on demand.",
    approach: "Finish any tool installation before cleaning.",
    paths: "The download store and known metadata files under ~/.cache/mise.",
    execution: "Compares selected paths with the reviewed filesystem snapshot before removal."
  },
  thumbnails: {
    mode: "snapshot", base: "thumbnails",
    eligibility: "Only matching previews of local files qualify. A file needs the expected name, image layout, and thumbnail metadata.",
    protected: "Original pictures and files, unknown files, shared and failure thumbnails, and unsupported image formats.",
    approach: "Leave thumbnails alone unless you want space back or need to rebuild previews. Expect folders to reload previews on the next visit.",
    paths: "~/.cache/thumbnails/{normal,large,x-large,xx-large}; direct files only.",
    execution: "Checks supported PNG encodings and dimensions, Thumb::URI and Thumb::MTime, and the name hash of a local file URI. The original file is not opened."
  },
  fontconfig: {
    mode: "snapshot", base: "fontconfig",
    eligibility: "Only files matching the supported Fontconfig index format and name qualify.",
    protected: "Installed fonts, settings, the cache marker, compatibility links, and unsupported index formats.",
    approach: "Leave the indexes in place unless you need the space or are troubleshooting font discovery.",
    paths: "~/.cache/fontconfig/<hash>-le64.cache-12; direct files only.",
    execution: "Checks the little-endian 64-bit v12 header and the directory name hash, then rechecks the selected files before unlinking."
  },
  mesa: {
    label: "Mesa Shader Cache", mode: "snapshot",
    contents: "Compiled graphics shaders that Mesa can rebuild.",
    purpose: "Cached shaders reduce compilation work when applications start.",
    eligibility: "Only verified version-1 multi-file cache blobs in standard hexadecimal buckets qualify.",
    consequence: "Games or graphics applications may stutter while shaders rebuild.",
    protected: "The cache index, marker, alternate cache layouts and unrecognized files.",
    recovery: "Mesa rebuilds the entries as applications use the shaders again.",
    approach: "Close graphics applications before reviewing and cleaning this cache.",
    paths: "~/.cache/mesa_shader_cache/<two hex digits>/<62 hex digits>.",
    execution: "Checks the observed Mesa header and payload checksum before reviewing each file."
  },
  yayArchives: {
    label: "Yay Package Archives", mode: "snapshot",
    contents: "Packages Yay already built and can install again.",
    purpose: "Keeping a copy avoids building or downloading the same package again.",
    eligibility: "An older unsigned archive can qualify when at least three distinct newer verified versions for the same package and architecture will remain.",
    consequence: "You may lose the quickest way to reinstall or roll back to an older build.",
    protected: "Installed packages, the kept versions, signed archives and signatures, tracked files, and source or build trees.",
    recovery: "Yay can rebuild packages if their sources remain available.",
    approach: "Keep an old copy you rely on for rollback. Avoid cleaning while Yay or makepkg is building.",
    paths: "~/.cache/yay/<package-base>/*.pkg.tar.{zst,xz,gz} in supported AUR checkouts.",
    execution: "Uses makepkg metadata, the Git index and vercmp. Retained archive identities are rechecked before each unlink. Structural checks do not authenticate unsigned archives."
  },
  yayLogs: {
    label: "Yay Build Logs", mode: "snapshot",
    contents: "Older copies of messages printed while a package was built.",
    purpose: "Logs help explain build failures or what changed in a build.",
    eligibility: "Only supported rotated logs tied to a verified build and ignored by the checkout's .gitignore qualify.",
    consequence: "Old build diagnostics may no longer be available.",
    protected: "Current logs, tracked files, source files, local edits, and unmatched or unfamiliar logs.",
    recovery: "Another build generates new logs. It cannot recreate the exact messages from an old build.",
    approach: "Keep old logs for builds you are troubleshooting. Clean only after the build has finished.",
    paths: "~/.cache/yay/<package-base>; direct x86_64 prepare, build, check, or package log rotations (.log.N).",
    execution: "Rechecks the top-level .gitignore, Git's ignored and untracked verdict, and the matching build archive or its earlier verified removal in this operation."
  },
  mise: {
    mode: "ageSnapshot", base: "mise",
    eligibility: "Only verified version lists that have not been accessed for over 30 days qualify.",
    protected: "Installed tools, project settings, task and environment caches, downloads, and other tool caches.",
    approach: "Keep the lists if you are about to work offline or often look up available versions.",
    paths: "~/.cache/mise/{node,python}/remote_versions-<hash>.msgpack.z in the supported format.",
    execution: "Mise 2026.12.6 on Linux x64 reruns its 30-day policy on temporary files with the reviewed access times. A different selection skips the whole group."
  },
  unknown: {
    label: "Inspect-only Cache Data", mode: "inspect",
    contents: "Files whose purpose or format Review Cleaner could not verify.",
    purpose: "Apps may keep both temporary and important data under the same cache folder.",
    eligibility: "Unavailable or unsupported evidence means files stay ineligible. Size alone never makes them safe to remove.",
    consequence: "This view does not remove these files.",
    protected: "All files in the unverified group, including any settings, credentials, or work mixed into it.",
    recovery: "Recovery depends on the app and might not be possible; this tool cannot verify it.",
    approach: "Use the application's own storage controls or documentation before removing unfamiliar data.",
    paths: "Unrecognized entries under ~/.cache and unsupported layouts or formats.",
    execution: "Read-only inspection. Size estimates can be unavailable."
  },
  protected: {
    label: "Protected Desktop Caches", mode: "inspect",
    contents: "Cache data owned by the Omarchy desktop and Quickshell.",
    purpose: "The running desktop may rely on these files to work and display correctly.",
    eligibility: "These directories are explicitly excluded from cleanup.",
    consequence: "Review Cleaner leaves these directories alone.",
    protected: "The entire Omarchy and Quickshell cache directories.",
    recovery: "Some files may be regenerated, but Review Cleaner does not assume that.",
    approach: "Leave desktop-managed caches in place.",
    paths: "~/.cache/omarchy and ~/.cache/quickshell.",
    execution: "Protected by the backend. These directories do not appear as selectable cleanup entries."
  },
  miseTools: {
    label: "Installed Mise Tools", mode: "inspect",
    contents: "Installed versions of tools you use in projects or from the command line.",
    purpose: "Different projects can need different versions of the same tool.",
    eligibility: "A version that looks unused can still be needed by a project Mise has not seen. This widget does not offer tool removal.",
    consequence: "Nothing is uninstalled. Removing a version outside this widget can break a project that needs it.",
    protected: "All installed tools, projects and their configuration.",
    recovery: "Reinstallation depends on the exact version and its download or build sources still being available.",
    approach: "Inspect with mise ls --prunable and check project requirements before deciding what to keep.",
    paths: "Usually ~/.local/share/mise/installs; Mise can configure another install path.",
    execution: "Information only. The widget does not run Mise tool-prune or uninstall commands."
  }
}

var cacheTopics = [
  { key: "thumbnails", short: "Thumbnails" }, { key: "fontconfig", short: "Fonts" },
  { key: "yayArchives", short: "Yay packages" }, { key: "yayLogs", short: "Yay logs" },
  { key: "mise", short: "Mise cache" }, { key: "unknown", short: "Inspect only" },
  { key: "protected", short: "Protected" }, { key: "miseTools", short: "Mise tools" }
]

function topic(key, baseMetadata) {
  var details = Object.prototype.hasOwnProperty.call(topics, key) ? topics[key] : topics.unknown
  var shared = details.base && baseMetadata ? baseMetadata[details.base] : null
  if (details.base && !shared) {
    shared = {
      label: { thumbnails: "Thumbnail Cache", fontconfig: "Fontconfig Cache", mise: "Mise Stale Cache" }[details.base],
      contents: "The short description for this cache is unavailable.",
      consequence: "Verified files in this group may be removed.",
      recovery: "See the application's documentation before relying on regeneration."
    }
  }
  return Object.assign({}, shared, details, {
    modeLabel: modes[details.mode],
    authorization: details.authorization || (details.mode === "inspect" ? "No authorization; cleanup is unavailable."
      : "No administrator access. Explicit confirmation is required.")
  })
}

function cacheTopicKeys(type) {
  if (type === "yay") return ["yayArchives", "yayLogs"]
  if (type === "yayOutput" || type === "miseDownloads") return [type]
  if (type === "thumbnails" || type === "fontconfig" || type === "mise" || type === "mesa" || type === "application") return [type]
  return ["unknown"]
}

function reviewTopics(category, items) {
  if (category !== "cache") return [category]
  var keys = []
  for (var i = 0; i < items.length; i++) {
    if (items[i].eligibility !== "eligible") continue
    var related = cacheTopicKeys(items[i].cacheType)
    for (var j = 0; j < related.length; j++) {
      if (related[j] !== "unknown" && keys.indexOf(related[j]) === -1)
        keys.push(related[j])
    }
  }
  return keys
}

var reasons = {
  ready: "The policy is available to review.",
  reviewed: "This entry passed the checks for review.",
  report_only: "Shown for inspection; this is not a reviewed deletion target.",
  transaction_busy: "Pacman is busy or its transaction lock already exists.",
  transaction_lock_unavailable: "The package database could not be locked safely.",
  unsupported_configuration: "The configured Pacman cache or database is unsupported.",
  configuration_changed: "The Pacman configuration changed during the operation.",
  preview_only: "This development build provides a read-only policy preview.",
  mise_atime_unavailable: "Mise version lists are inspection-only on filesystems that do not record access times.",
  inventory_changed: "Package archives changed during the preview. Refresh once the package cache is idle.",
  unsupported_paccache: "This paccache version is not supported.",
  helper_unavailable: "Preview only. Pacman cleanup requires the matching optional helper and PolicyKit action.",
  helper_outdated: "The installed 2.0.0 helper supports only three retained versions. Install the matching 2.0.1 helper to change the retention.",
  authorization_dismissed: "Authorization was cancelled.",
  authorization_failed: "Authorization was denied or could not be obtained.",
  authorization_unavailable: "PolicyKit authorization is unavailable.",
  no_candidates: "No older package archives matched the policy.",
  preview_unverifiable: "The package cache or preview could not be verified.",
  tool_unavailable: "Journal cleanup or PolicyKit is unavailable.",
  unknown_cache: "Unknown cache or application data is kept.",
  protected_cache: "Omarchy and Quickshell data is protected.",
  mesa_unverified: "This is not a verified, supported Mesa shader cache entry.",
  thumbnail_layout_unsupported: "This thumbnail layout is not supported.",
  thumbnail_unverified: "No supported thumbnail files could be verified.",
  fontconfig_unverified: "No supported Fontconfig cache files could be verified.",
  yay_checkout_unverified: "The Yay checkout or its Git index could not be verified.",
  yay_retention_changed: "The newer archives could not be verified as present and unchanged.",
  yay_log_eligibility_changed: "The rotated log's Git ignore rules or build archive could not be verified.",
  yay_no_candidates: "No verified older packages or rotated build logs qualify.",
  mise_no_candidates: "No verified version lists matched the 30-day access policy.",
  mise_layout_unsupported: "This Mise cache is outside the supported version-list locations.",
  developer_check_unavailable: "The developer cache, tool version, or configuration could not be verified.",
  unsupported_cache_location: "The cache or application data location is unsupported.",
  unsafe_cache_group: "The cache folder is missing, inaccessible, or could not be verified.",
  unsafe_root: "A required folder is missing, inaccessible, or could not be verified.",
  mount_boundary: "A mount or filesystem boundary prevents verification.",
  root_changed: "A required folder changed during the operation. Refresh to review again.",
  snapshot_changed: "This entry changed after review. Refresh to review it again.",
  unverifiable_tree: "The contents changed or exceeded the limits for verification.",
  multiply_linked: "A file has another hard link, so this entry is kept.",
  special_node: "This entry contains a special filesystem object and is kept.",
  cache_verifier_unavailable: "The cache-file verifier is unavailable; it needs Python 3.",
  operation_busy: "Another Review Cleaner operation is running.",
  lock_unavailable: "Review Cleaner's private operation lock is unavailable.",
  scratch_unavailable: "Review Cleaner's private working directory is unavailable.",
  enumeration_failed: "The listing could not be completed.",
  scan_limit: "The listing exceeded the review limit.",
  unsupported_filename_encoding: "A path cannot be displayed safely.",
  category_absent: "The folder is no longer present.",
  metadata_unverifiable: "The matching Trash record could not be verified.",
  metadata_changed: "The matching Trash record changed during cleanup.",
  sidecar_retained: "The matching Trash record was kept.",
  sidecar_removal_uncertain: "Removal of the matching Trash record could not be confirmed.",
  entry_changed_or_removal_failed: "A reviewed file changed or could not be removed.",
  invalid_protocol: "The cleanup request format was not accepted.",
  invalid_request: "The cleanup request was invalid or exceeded its limits."
}

function reason(code) {
  return Object.prototype.hasOwnProperty.call(reasons, code)
    ? reasons[code] : "This operation could not be verified."
}
