# Optional Pacman PolicyKit helper

This package is separate from the bar plugin. The plugin can preview the
standard Pacman cache without it and never installs or upgrades it. Install it
only if you want the widget to prune Pacman's standard cache. Trash, User
Cache, Yay, Mise and Journal do not use this package.

The helper requires Pacman's standard root, cache and database paths. The
`2.0.1-1` helper supports a single Btrfs subvolume mounted at
`/var/cache/pacman/pkg` and the widget's retention choice. It checks the
subvolume root and mount table, validates the retention count again,
requires every candidate to be on the cache device, and rejects nested mounts,
stacked mounts, other dedicated cache mounts, and database mounts.

## Build and install on Arch

From the trusted **v2.0.1** source checkout, stage the recipe and its local
inputs in a clean directory and build as your regular user:

```bash
build_dir=$(mktemp -d)
cp packaging/PKGBUILD scripts/review-cleaner-pacman \
  packaging/org.omarchy.reviewcleaner.pacman.policy LICENSE "$build_dir/"
(cd "$build_dir" && makepkg)
```

Have `makepkg` and the recipe's dependencies installed first. The recipe
checks source hashes and has no network sources or installation hooks.
Build and sign through your distribution workflow if you distribute the package.
To install or upgrade the trusted local build, run from an administrator
terminal (adjust the extension if your `PKGEXT` differs):

```bash
sudo pacman -U "$build_dir/omarchy-review-cleaner-pacman-2.0.1-1-any.pkg.tar.zst"
pkaction --action-id org.omarchy.reviewcleaner.pacman.prune
```

To remove the helper and action and return to preview-only mode:

```bash
sudo pacman -R omarchy-review-cleaner-pacman
```

## Package and authorization contract

The plugin checks the exact helper and action contents. The published
`2.0.0-1` package still works for an unmounted standard cache and database
with its fixed three-version retention, but must be upgraded for the Btrfs
layout or any other retention choice. The package owns these two runtime
paths; do not run the helper from a plugin checkout as root:

| Path | Owner and mode |
|---|---|
| `/usr/libexec/review-cleaner-pacman` | `root:root`, `0755` |
| `/usr/share/polkit-1/actions/org.omarchy.reviewcleaner.pacman.policy` | `root:root`, `0644` |

The action is `org.omarchy.reviewcleaner.pacman.prune`. It matches only
`pkexec /usr/libexec/review-cleaner-pacman prune`; an active local session
must obtain administrator approval, without retaining it. The helper accepts
only that operation and one optional retention count from one to five, which
it validates again before changing the native policy. It refuses other
privileged arguments, custom Pacman paths, and versions other than
paccache `1.13.1`. The package depends on unversioned `pacman-contrib` so Arch
can upgrade it normally. The plugin checks ownership, mode, file type, and the
hashes of **both** artifacts before offering Pacman cleanup or dispatching
authorization. An unprivileged `check-version` request against the matching
installed helper refuses incompatible versions before opening PolicyKit; the
helper rechecks the version after approval and before reserving the lock.

Perform upgrades while cleanup is idle. A missing or mismatched helper and
action leave Pacman in preview-only mode. Package removal leaves the plugin,
archives, database, and any existing `db.lck` alone. Package lifecycle and
authorization were verified in a disposable Arch guest using an active local
text agent; the Pacman action was not tested with a desktop graphical agent.
After native removal starts, a caller exit can leave the helper running to
completion. A stopped native removal can leave some archives already removed.

## Recovering an interrupted reservation

The helper prepares a private root-owned `0600` file
`/var/lib/pacman/.review-cleaner-lock.*`, then publishes an atomic hard link to
`/var/lib/pacman/db.lck`. Both names reference the same inode. The file starts
with `Review Cleaner Pacman lock v1` and records the boot ID and helper PID.
Orderly exit checks both names against the recorded inode before removing
the lock. SIGKILL, power loss, and abrupt shutdown can leave one or both
names. The helper does not steal an existing lock.

Before recovering an abandoned reservation:

1. Stop new package activity. Verify that no Pacman, Yay, helper, paccache,
   or child process from the interrupted operation is running. A dead PID is
   insufficient by itself: a child can still be active and a PID can be reused.
2. Inspect both paths without following links. For a current helper lock,
   verify the regular root-owned file, marker, and matching device and inode
   of `db.lck` and its `.review-cleaner-lock.*` name. Compare the recorded boot
   ID with `/proc/sys/kernel/random/boot_id`. A stale stage file by itself does
   not reserve the database. Treat an unmarked, mismatched, or legacy lock as
   a separate Pacman incident; do not use the helper procedure to remove it.
3. With package activity still stopped, remove only the confirmed abandoned
   names. If ownership or process state is unclear, leave them in place and
   use the system administrator's recovery procedure. Rescan the cache:
   removing the lock does not undo any completed archive deletions.

The lock coordinates libalpm clients. It cannot prevent an unrelated
privileged cache writer from acting after the helper's final preflight.
Pacman can leave an empty private `download-XXXXXX` directory after a local
package install. The helper leaves these directories untouched and requires
them to be empty before privileged pruning.
