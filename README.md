# Review Cleaner 2.0.1

A small broom in the Omarchy bar that opens a review-first disk cleanup card.
Trash offers a reviewed snapshot. Pacman and Journal use separate policy
confirmations: the native tool re-evaluates its own scope when the policy runs.
User Cache offers selectable groups of verified, regenerable files.

![Review Cleaner preview](preview.png)

## Features

- An overview with **Pacman Cache**, **User Cache**, **Yay Cache**, **Mise Cache**,
  **Trash**, and **System Journal**. The first scan runs as you open the card;
  drill into a category to review it on its own.
- The overview adds discovered usage across all six categories. User Cache
  excludes the Yay and Mise trees counted in their own rows. Each row separates
  usage from verified eligibility so far or the native policy.
  The headline shows a partial sum when some totals are unavailable. Usage is
  an estimate, not promised savings.
- The dashboard shows when the listing was last scanned. Refresh before
  confirming a scan more than five minutes old.
- Pacman shows how many archives the selected retention policy would remove.
  Choose one to five versions to keep; three is recommended, and the preview
  is recalculated for that choice.
- Trash shows estimated logical payload sizes and allows a second review
  before cleanup. These estimates are not a measurement of reclaimed space.
- Trash cleanup sends the reviewed snapshot to the backend, including
  a fingerprint of every descendant of each reviewed directory.
- Scans leave reviewed data untouched and run through `Quickshell.Io.Process`; the widget does
  not use `bar.run()` for data collection.
- No network access, telemetry, or persisted game/history data.
- The inspection and confirmation views explain each cleanup in plain language,
  with optional technical details for paths, execution, and authorization.

See the [release notes](RELEASE_NOTES.md) and [changelog](CHANGELOG.md)
for changes since 1.0.3. The offline guides describe the supported cleanup
scope; a guide never makes a file eligible.

## What each tab does

### Pacman Cache

Uses [`paccache` 1.13.1](https://man.archlinux.org/man/paccache.8.en) to preview
older package archives and signatures. The preview is bounded and uses NUL
records; it is not the deletion list authorized by the user.

Choose how many archive versions to keep per package and architecture. Three
is recommended; the range is one to five. Changing the choice rescans the
cache, so the preview always describes the selected policy.

With the separately installed Pacman helper and its PolicyKit action, explicit
confirmation runs the native removal policy with the same retention in
`/var/cache/pacman/pkg`. The helper validates the count again and refuses
anything outside the supported range. The
policy does not uninstall packages. The helper uses `/etc/pacman.conf` to
verify the standard system root, cache and `/var/lib/pacman` database. Custom
configuration, unsupported archive names or versions, missing authorization
components, and unsafe cache contents do not enable cleanup. The revised
helper supports a single Btrfs subvolume mounted exactly at
`/var/cache/pacman/pkg`. Nested mounts, other dedicated cache mounts, and
database mounts are refused.
If the helper is unavailable, any verified candidates remain visible as a preview. If
there are no candidates, the button explains that there are no older
archives to review. Neither state requests administrator approval.

The helper reserves libalpm's `db.lck` before validating live candidates and
running paccache. It verifies that the preview leaves the chosen number of
distinct newer versions, rechecks the inventory before native removal, and checks afterward
that retained files are unchanged. Tools that bypass that lock or use another
database can still race. An existing lock is never removed. See the
[optional helper and recovery documentation](packaging/README.md).

### Journal

Reports `journalctl --disk-usage` as visible active-plus-archived usage, when
available. Policy confirmation runs:

```sh
pkexec /usr/bin/journalctl --vacuum-size=50M
```

No exact path list or reclaimed-space estimate is presented. The threshold
applies to archived files only; active journal files remain.
Visible before/after journal usage, when available, is rounded and may have a
different scope from the privileged command. It is not a measurement of
reclaimed filesystem space. Zero usage and unavailable usage are distinct.

### Trash

Lists the top-level entries in `~/.local/share/Trash/files` in a continuous
list with recursive sizes for reviewed entries. Scroll to discover more,
select entries individually, or use **Select All Eligible** to finish checking
the category before selecting. Scrolling keeps your selection. Refresh if
external changes shift the listing. The size of a valid file is
not a reason to block it. Confirming removes only the explicitly
selected entries whose
full tree, root identities, and matching `~/.local/share/Trash/info/*.trashinfo`
state still match the review. An unchanged sidecar is removed only after
confirmed full removal of its payload. Partial or uncertain removal preserves
the sidecar. Cleanup never uses the sidecar's `Path=` value as a target.

### User Cache

Lists cache groups under `~/.cache`. Select an eligible group or expand it to
inspect and select individual files. **Yay Cache** and **Mise Cache** provide
the same controls for their own eligible data. One confirmation reviews the
exact selection, which is cleaned in bounded batches. Changed files are
rechecked before removal; the directory and unrecognized contents stay in place.
Nothing is selected by default, and refreshing or changing category clears the
selection. Expand **About this cleanup** for the full explanation and technical
details. Open **Protected and inspect-only data** to see what was not eligible.

| Cache | Eligible files and effects |
|---|---|
| [Freedesktop thumbnails](https://specifications.freedesktop.org/thumbnail-spec/latest/thumbsave.html) | Direct files in `thumbnails/{normal,large,x-large,xx-large}`. The verifier checks that the PNG fits its size class and supported encoding (8-bit, non-interlaced RGB, RGBA or grayscale with alpha), that its `Thumb::URI` hashes to the name, and that `Thumb::MTime` is present. Only local `file:///` thumbnails with supported PNG text metadata are eligible. Failure markers, shared thumbnails, nested files, and unsupported encodings are kept. Previews may load more slowly while applications regenerate them; regeneration requires accessible originals. |
| [Fontconfig disk cache](https://fontconfig.pages.freedesktop.org/fontconfig/fontconfig-user.html) | Direct `fontconfig/<hash>-le64.cache-12` files matching the v12 [on-disk header and directory hash](https://gitlab.freedesktop.org/fontconfig/fontconfig/-/blob/main/src/fccache.c). Older formats, compatibility symlinks, `CACHEDIR.TAG`, configuration and font files are kept. Fontconfig rebuilds the indexes as needed; the next font lookup may take longer. |
| Yay local package archives | Direct unsigned makepkg packages in a verified AUR checkout under `~/.cache/yay`. Keeps at least three strictly newer verified versions per package and architecture, ordered by `vercmp`. Removing old archives removes some local downgrade or reuse options. Yay can rebuild packages if their sources are still available. |
| Yay rotated build logs | Select a Yay checkout to remove eligible older package archives and supported, Git-ignored `prepare`, `build`, `check`, or `package` log rotations tied to a verified build. Current and tracked logs are kept. A new build generates new logs; the old diagnostics aren't recreated. |
| Mise version-list cache | Only verified remote-version metadata directly under `~/.cache/mise/{node,python}` is eligible. Mise's native **30-day since last access** policy runs on an isolated inventory with matching access times. If it still selects the same files at confirmation, Review Cleaner removes only those exact files. Mise refetches the lists as needed; an offline lookup may have to wait for connectivity. |
| Mesa multi-file shader cache | Verified v1 blobs with the standard hexadecimal bucket and filename, supported headers and matching payload checksums under `~/.cache/mesa_shader_cache`. The index, marker, alternate layouts and unrecognized formats are kept. Mesa can rebuild the shaders; applications may briefly stutter while it does. |

`~/.cache/omarchy` and `~/.cache/quickshell` remain protected. Unknown caches
are inspect-only, including Chromium's [profile-dependent cache paths](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/user_data_dir.md)
and Mesa's alternate [shader-cache backends](https://docs.mesa3d.org/envvars.html#envvar-MESA_SHADER_CACHE_DIR).
Custom absolute `XDG_CACHE_HOME` locations
and overlapping XDG settings, state, or data locations do not enable cleanup.

### Developer cache scope

- **Yay:** Native integration was verified with Yay `13.1.0` and makepkg
  `7.1.0`; other versions have not been validated. Review Cleaner checks the
  default build directory, AUR origin, Git
  index, and package archive inventory, including `.PKGINFO`, `.BUILDINFO`,
  and `.MTREE`. These are structural and metadata checks; unsigned archives
  are not cryptographically authenticated. Cleanup uses individual unlinks
  and does not run `yay -Sc`, `git clean`, a `PKGBUILD`, or uninstall a package. It keeps
  signed archives and signatures, checked-in files (including local edits),
  source/build trees, settings, and unrecognized data. Lua configuration,
  alternative build roots, linked checkouts, and split indexes are unsupported.
  Eligibility is limited to direct `.pkg.tar.{zst,xz,gz}` archives and rotated
  `x86_64` logs.
- **Yay rechecks:** Before each package unlink, the backend checks the reviewed
  identities of the verified archives it plans to retain for that package and
  architecture. For a rotated log, it rechecks the checkout's top-level
  `.gitignore` and asks Git whether the log is still ignored and untracked. The
  build archive must match the review or already have been removed by this
  cleanup. Changed evidence stops the checkout; an earlier completed unlink
  yields a partial result. The operation lock does not coordinate with a
  running build, and the final pathname checks and unlink are not atomic.
- **Mise:** The supported native command is `mise cache prune <tool>` with
  Mise 2026.12.6 on Linux x64. The Review Cleaner policy uses a fixed 30 days
  and does not load project or user settings. A different cache root or
  conflicting age override in the environment makes it unavailable. On
  `noatime` mounts these version lists are inspect-only. Mise
  receives temporary empty files with the original access times; it never
  receives the real cache or any install tree. State, environment caches,
  task artifacts, downloads, and other tool caches are kept.
- **Unused Mise tool versions are inspect-only.** Mise's own
  `mise ls --prunable` and `mise prune --tools --dry-run` are inspection
  commands. They can miss dependencies in projects Mise has never loaded,
  and tools used only in ad hoc runs may look unused. There is no uninstall
  action in Review Cleaner.

Sizes are logical bytes. Eligible rows show the bytes of removable files and
the size of other contents kept when available. Yay and Mise review direct
files only and omit a kept size for the rest of the tree. Inspect-only estimates count regular files
and symlinks (the link itself) once per inode within each row; they exclude
directory metadata and special nodes. Unverifiable or over-limit estimates
show as unavailable. The selected total is not measured reclaimed space.

## Requirements

- Omarchy 4.5+ with the shell plugin system.
- Bash, GNU coreutils/findutils (`find`, `stat`, `sort`, `sha256sum`, `xargs`,
  `mktemp`, `unlink`, `timeout`), `iconv`, and `flock` from util-linux.
- `/usr/bin/python3` (Python 3.9+, standard library) verifies formats for
  User Cache cleanup; inspection is available without it.
- `/usr/bin/git`, `bsdtar`, and `vercmp` verify Yay's build output without
  running Yay. Mise stale-list cleanup requires `/usr/bin/mise` 2026.12.6
  on Linux x64.
- A private systemd runtime directory at `/run/user/$UID` and readable Linux
  `/proc/self/mountinfo`. The backend verifies and locks a private directory
  there to serialize its own Scan and Clean operations.
- `paccache` 1.13.1 from `pacman-contrib`, `pacman-conf`, and `vercmp` for the
  supported Pacman policy.
- `journalctl` from systemd for the Journal tab.
- `pkexec` and a working PolicyKit authentication agent for confirmed Pacman
  and Journal cleanup.
- A Nerd Font is recommended for the broom glyph.

No packages are downloaded at runtime.

## Install

Install the plugin as your normal desktop user:

```bash
omarchy plugin add https://github.com/Aashutosh31/omarchy-review-cleaner.git --enable
```

Choose a bar location when prompted and open Review Cleaner from the broom
icon. After an update, if the popup still shows an old interface, close it and
run `omarchy restart shell` while cleanup is idle. To remove the widget:

```bash
omarchy plugin remove aashutosh31.reviewcleaner
```

### Optional Pacman helper

Installing the widget requires no administrator access. For Pacman **cleanup**
(rather than preview), follow the [separate Arch package instructions](packaging/README.md)
using the matching helper. The published `2.0.0-1` helper remains compatible
with unmounted standard cache paths, but its retention is fixed at three
versions; Btrfs cache-subvolume cleanup and a selectable retention require the
revised `2.0.1-1` helper.
The plugin requests fresh administrator approval
for each Pacman cleanup. Journal uses the system's existing `journalctl`
and PolicyKit; it does not need this helper. Removing the widget does not
remove the separately installed package.

## Safety model

- The backend refuses root or a changed effective UID. It validates an entire
  filesystem request's shape and scope before processing any candidate. Paths
  are passed as arguments, never interpolated into a shell string.
- Trash and User Cache cleanup receive the reviewed snapshot (path, size, inode, and
  a SHA-256 fingerprint) from the widget. The fingerprint covers each entry's
  path, type, device, inode, size, mtime, ctime, and link count. It also binds the identities
  of the category roots and their ancestors and, for Trash, the matching
  sidecar's metadata or verified absence. The backend recomputes it before
  removal.
- User Cache independently classifies each group in Scan and Clean, binds the
  approved file list to the same tree fingerprint, and unlinks only those
  files. It never follows embedded URIs or directory names. Groups with
  unverified trees, hard links or special entries are ineligible. Validation
  for thumbnails, Fontconfig, Mesa, and Mise metadata uses 4 MiB format-verifier
  and 64 MiB group budgets. Large supported groups are broken into independently
  reviewed files. Yay still bounds archive checks, extracted metadata output,
  and elapsed verification time. Very large or actively changing caches may
  be skipped.
- Reviewed directories are not removed with `rm -rf`. The backend enumerates
  and verifies the tree, then deletes exactly that record list, children before
  parents. New names that are absent from the manifest are not removal
  targets; `rmdir` cannot remove a directory containing an unreviewed child.
- Before each mutation the backend rechecks root identities, relevant parent
  directories, the entry, and mount topology. Files and links use full
  recorded metadata. Directories use device, inode and type because removing
  a child legitimately changes other directory metadata.
- Trash cleanup is limited to direct children of the Trash `files` directory.
  Special nodes, multiply linked files, and unverifiable trees are blocked.
  Reviewed symbolic links are unlinked as links; their targets are not used.
- A verified missing category directory is reported as empty. An unsafe or
  unverifiable root is reported as unavailable. Missing Trash metadata storage
  while the payload root exists is unavailable.
- Scan and Clean refuse symlinked directory components, mountpoints in the
  category trees (including same-device binds), and unexpected device
  boundaries. An ordinary separately mounted home filesystem is supported.
  System mounts above `HOME` are part of the trusted layout; Linux mountinfo
  cannot always distinguish a bind of a whole filesystem root from an
  ordinary filesystem mount. A mount table change during an operation stops
  further deletion. Unsupported or unavailable roots fail closed.
- These are pathname and metadata checks. File contents are not hashed.
  Bash cannot atomically validate and unlink a target: a concurrent process
  that swaps a name, parent, root, or mount after the last check can still
  defeat pathname checks. The fingerprint is stale-review detection, not a
  security boundary against other processes running as the same user.
  The payload name could also reappear, or the sidecar be replaced, after the
  final absence or sidecar check. The operation lock coordinates Review
  Cleaner instances, not file managers or other writers.
- Pacman cleanup is a native policy on the standard package cache through the
  separately installed root-owned helper. The review chooses the retention and
  the helper validates it again. Its preview is advisory.
- Journal cleanup uses a fixed `pkexec /usr/bin/journalctl --vacuum-size=50M`
  command only after explicit confirmation; PolicyKit handles authentication.
  It does not use `sudo` or remove arbitrary journal files.
- Closing the popup is blocked while cleanup is running. Once the native
  command has started, closing or exiting the shell does not reliably stop
  it. An interruption may leave a partial result; rescan before retrying.
- The widget does not call `bar.run()` for scans or cleanup.
- All dynamic text is rendered as `Text.PlainText`.

## Local validation

```bash
omarchy plugin validate .
qmllint -I "$OMARCHY_PATH/shell" ./*.qml
bash -n scripts/cleaner-backend.sh
bash -n scripts/review-cleaner-pacman
```

The backend can be tested without deleting anything:

```bash
bash scripts/cleaner-backend.sh scan pacman v1 example-scan
bash scripts/cleaner-backend.sh scan pacman v1 example-scan 2
bash scripts/cleaner-backend.sh scan journal v1 example-scan
bash scripts/cleaner-backend.sh scan trash v1 example-scan
bash scripts/cleaner-backend.sh scan cache v1 example-scan
```

The versioned filesystem protocol accepts only a reviewed snapshot:

```text
cleaner-backend.sh clean <trash|cache> v1 <request-id> <path> <size> <inode> <tree> [...]
```

The backend validates the complete request before processing it, and echoes
the version, request ID, category and operation. Cleanup reports each item by
its submitted index, with `removed`, `skipped`, `partial`, `failed` or
`uncertain` status and a reason code. A refused request may have no item
outcomes. A missing or malformed result does not establish what was removed.
Limits include 128 top-level entries, 64 KiB of cleanup arguments, 1 KiB per
display path, and 2,048 records or 1 MiB of path data per reviewed tree. Names
that cannot be transported safely are refused, and external command output
is bounded. Trash and cache Scan return up to 32 top-level entries per internal batch. The
per-tree verification bound still applies to each individual Trash directory.
Journal and Pacman take only `v1` and a request ID, with no path
list or command arguments. Pacman may add one retention count from one to
five; the helper accepts only the same range. Their outcome describes whether
the policy ran, not a set of removed files.

## License

MIT. See `LICENSE`.
