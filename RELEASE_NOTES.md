# Review Cleaner v2.0.1

This hotfix makes large Trash and supported cache inventories reviewable in
continuous lists, separates discovered and reviewed storage estimates, and adds verified
Mesa multi-file shader cache cleanup. Completed category scans stay available
while other scans finish. Pacman lets you choose how many archive versions to
keep, three by default, and previews that policy before confirmation. The
revised optional Pacman helper supports the standard Btrfs package-cache
subvolume and validates the retention choice again. See the
[changelog](CHANGELOG.md).

## v2.0.0

Review Cleaner now opens a six-category dashboard with estimates, a separate
review step, and offline explanations of what each cleanup can remove.

| Cleanup | Supported scope |
|---|---|
| Trash | Explicitly selected entries that still match their review |
| Thumbnail cache | Verified local Freedesktop thumbnails in the standard size directories |
| Fontconfig cache | Verified v12 little-endian 64-bit indexes |
| Yay package archives | Verified older unsigned build archives; at least three newer versions are kept |
| Yay build logs | Verified rotated logs; active and tracked logs are kept |
| Mise version lists | Verified stale Node and Python version metadata; installed tools are kept |
| Pacman package cache | Standard system cache, selected number of newest versions per package and architecture (default three); requires the optional helper and administrator approval |
| System Journal | Native 50 MiB archive policy with administrator approval; active journals are kept |

The widget installs without elevated access. Pacman stays in preview-only mode
without the matching [optional Arch helper](packaging/README.md). The
[README](README.md) covers installation, supported versions, protected data,
and limits. See the [changelog](CHANGELOG.md) for the release changes.
