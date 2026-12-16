# Changelog

## 2.0.3

- Hide the popup during cleanup and reopen it to see progress or results.
  The bar icon shows when cleanup is running.
- Reduce cleanup overhead by processing more entries per bounded batch and
  skipping UTF-8 conversion for printable ASCII paths. Deletion checks remain
  in place.

## 2.0.2

- Select All gathers the remaining Trash entries in one request. Cache views
  load eligible entries in bulk so selection does not restart scanning.
- Review and select whole disposable application cache folders, including
  browser disk and code caches, thumbnails, and Mesa shaders.
- Make Mise downloads and generated metadata selectable without a waiting
  period, and let users choose which untracked Yay packages and verified
  rotated build logs to remove without a fixed retention rule.
- Keep explicit confirmation and recheck selected files and folders before
  removing them. App profiles, credentials, desktop caches, installed tools,
  and tracked source remain outside the cleanup scope.

## 2.0.1

- Show pending scans per category and reuse completed results during navigation.
- Support a Btrfs subvolume at the standard Pacman cache root with the revised
  optional helper. Nested mounts and custom paths remain unsupported.
- Choose how many Pacman archive versions to keep (one to five, three by
  default). The preview follows the choice, and the optional helper validates
  it again before removing anything.
- Browse Trash and cache inventories in continuous lists. Select individual
  entries, entire eligible cache groups, or all eligible entries in a category.
  A single confirmation runs large selections in bounded batches.
- Separate discovered storage, verified cleanup candidates, protected sizes
  and unavailable estimates. Show Pacman preview or cache usage and visible
  Journal usage separately from reviewed cleanup estimates.
- Support verified Mesa multi-file shader cache blobs. Keep the index, marker,
  unknown formats and unrelated application data.

## 2.0.0

- Added a six-category dashboard with scan freshness, an explicit review step,
  structured results, and offline explanations of eligibility and recovery.
- Trash cleanup now acts only on selected entries whose reviewed payload and
  metadata still match. User Cache is limited to verified thumbnail and
  Fontconfig files; protected and unknown contents remain inspect-only.
- Added reviewed cleanup for supported Yay archives and rotated logs, and
  stale Mise Node and Python version lists. Installed tools are kept.
- Pacman is preview-only by default. The optional Arch helper applies a
  fixed three-version retention policy with fresh administrator authorization
  and libalpm transaction locking. The UI explains when the helper is missing
  or there are no candidates.
- Journal cleanup uses a fixed 50 MiB archive policy and preserves active
  journal files. Visible estimates and usage are no longer shown as measured
  reclaimed space.
