"""Classify regular cache files from an already bounded metadata manifest.

The Bash backend owns all filesystem mutations. This read-only verifier never
opens an original image, font, or path obtained from embedded metadata.
"""

import functools
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zlib


MAX_FILE_BYTES = 4 * 1024 * 1024
MAX_VALIDATION_BYTES = 64 * 1024 * 1024
MAX_RECORDS_BYTES = 2 * 1024 * 1024
THUMBNAIL_SIDE = {"normal": 128, "large": 256, "x-large": 512, "xx-large": 1024}
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
THUMBNAIL_NAME = re.compile(rb"[0-9a-f]{32}\.png")
FONTCONFIG_NAME = re.compile(rb"[0-9a-f]{32}-le64\.cache-12")
MESA_NAME = re.compile(rb"[0-9a-f]{62}")
PACKAGE_BASE = rb"[a-z0-9@._+-]+"
PACKAGE_ARCHIVE = re.compile(rb"(" + PACKAGE_BASE + rb")-([A-Za-z0-9._+:]+-[0-9]+(?:\.[0-9]+)?)-"
                             rb"([A-Za-z0-9_]+)\.pkg\.tar\.(?:zst|xz|gz)")
ROTATED_LOG_SUFFIX = re.compile(rb"\.log\.[1-9][0-9]{0,5}$")
YAY_GIT = ["/usr/bin/git", "--no-optional-locks", "--literal-pathspecs",
           "-c", "core.fsmonitor=false", "--git-dir=.git", "--work-tree=."]
YAY_GIT_ENV = {"PATH": "/usr/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1",
               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_OPTIONAL_LOCKS": "0"}
REMOTE_VERSIONS = re.compile(rb"remote_versions-[0-9a-f]{32}\.msgpack\.z")
MISE_TOOLS = {b"node", b"python"}
VERSION_RECORD = re.compile(
    rb"\x82\xa7version([\xa1-\xbf])([0-9A-Za-z.+_-]+?)"
    rb"\xaacreated_at(?:\xc0|([\xb4-\xbf])([0-9T:Z.+-]+))"
)


def thumbnail(data, name, side, spend):
    if not data.startswith(PNG_SIGNATURE):
        return False
    offset = len(PNG_SIGNATURE)
    pixels = bytearray()
    metadata = {}
    row_bytes = height = 0
    after_pixels = ended = False
    while offset + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 8 + size
        if end + 4 > len(data):
            return False
        body = data[offset + 8:end]
        if zlib.crc32(data[offset + 4:end]) != struct.unpack_from(">I", data, end)[0]:
            return False
        if kind == b"IHDR":
            if offset != len(PNG_SIGNATURE) or size != 13:
                return False
            width, height, depth, color, compression, filtering, interlace = struct.unpack(">IIBBBBB", body)
            if not (0 < width <= side and 0 < height <= side and depth == 8
                    and color in {2, 4, 6} and compression == filtering == interlace == 0):
                return False
            row_bytes = 1 + width * {2: 3, 4: 2, 6: 4}[color]
        elif not row_bytes:
            return False
        elif kind in {b"tEXt", b"zTXt", b"iTXt"}:
            key, delimiter, value = body.partition(b"\0")
            if key in (b"Thumb::URI", b"Thumb::MTime"):
                if kind != b"tEXt" or not delimiter or key in metadata:
                    return False
                metadata[key] = value
        elif kind == b"IDAT":
            if after_pixels:
                return False
            pixels.extend(body)
        elif kind == b"IEND":
            ended = size == 0 and end + 4 == len(data)
            break
        elif kind[:1].isupper() or kind in {b"acTL", b"fcTL", b"fdAT"}:
            return False  # Other critical chunks and animated PNGs are unsupported.
        if pixels and kind != b"IDAT":
            after_pixels = True
        offset = end + 4
    uri = metadata.get(b"Thumb::URI", b"")
    if (not ended or not pixels or not re.fullmatch(rb"file:///[!-~]+", uri)
            or not re.fullmatch(rb"-?[0-9]{1,19}", metadata.get(b"Thumb::MTime", b""))
            or hashlib.md5(uri, usedforsecurity=False).hexdigest().encode() != name[:32]):
        return False
    expected = row_bytes * height
    spend(expected)
    decoder = zlib.decompressobj()
    try:
        rows = decoder.decompress(pixels, expected + 1)
    except zlib.error:
        return False
    return (len(rows) == expected and decoder.eof and not decoder.unused_data
            and all(value <= 4 for value in rows[::row_bytes]))


def fontconfig(data, name, size):
    if len(data) < 72:
        return False
    magic, version, declared_size, directory, dirs, count, _, fontset = struct.unpack_from("<IIqqqiiq", data)
    if (magic != 0xFC02FC04 or version != 12 or size != declared_size
            or not 72 <= directory < dirs <= fontset <= size - 16
            or not 0 <= count <= (fontset - dirs) // 8 or directory >= len(data)):
        return False
    location, terminator, _ = data[directory:dirs].partition(b"\0")
    return bool(terminator and location.startswith(b"/")
                and hashlib.md5(location, usedforsecurity=False).hexdigest().encode() == name[:32])


def identity(details):
    return (details.st_dev, details.st_ino, details.st_size, details.st_nlink,
            details.st_mode, details.st_uid, details.st_mtime_ns, details.st_ctime_ns)


def bounded_command(argv, limit=65536, *, env=None, cwd=None, descriptors=()):
    with subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=env, cwd=cwd, pass_fds=descriptors) as process:
        output = process.stdout.read(limit + 1)
        if len(output) > limit:
            process.kill()
            raise ValueError("command output limit")
        if process.wait() != 0:
            raise ValueError("command failed")
        return output


def regular_file(name, directory, expected, *, noatime=False):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    fd = os.open(name, flags | (os.O_NOATIME if noatime else 0), dir_fd=directory)
    entry = os.fdopen(fd, "rb")
    observed = os.fstat(fd)
    if (not stat.S_ISREG(observed.st_mode) or observed.st_uid != os.geteuid()
            or observed.st_mode & 0o022 or identity(observed)[:4] != expected):
        entry.close()
        return None
    return entry


def qualified(category, side, name, directory, expected, spend):
    entry = regular_file(name, directory, expected)
    if entry is None:
        return False
    with entry:
        before = os.fstat(entry.fileno())
        limit = min(before.st_size, 4096) if category == "fontconfig" else before.st_size
        spend(limit)
        data = entry.read(limit)
        if len(data) != limit or identity(os.fstat(entry.fileno())) != identity(before):
            raise ValueError("unstable cache file")
        if category == "thumbnails":
            return thumbnail(data, name, side, spend)
        if category == "mesa":
            return mesa_blob(data)
        return fontconfig(data, name, before.st_size)


def mesa_blob(data):
    # Mesa multi-file cache v1: driver and GPU keys, architecture/flags,
    # aligned item type, complemented CRC32, original length, payload.
    if data[:1] != b"\x01":
        return False
    driver_end = data.find(b"\0", 1, 130)
    if driver_end < 0 or not re.fullmatch(rb"[0-9a-f]{40,128}", data[1:driver_end]):
        return False
    gpu_end = data.find(b"\0", driver_end + 1, driver_end + 130)
    if (gpu_end < 0 or not re.fullmatch(rb"[\x20-\x7e]{1,128}", data[driver_end + 1:gpu_end])
            or data[gpu_end + 1:gpu_end + 2] != b"\x08"):
        return False
    offset = (gpu_end + 10 + 3) & ~3
    if len(data) <= offset + 12:
        return False
    item_type, crc, original_size = struct.unpack_from("<III", data, offset)
    # Only the observed no-metadata format; other Mesa layouts stay protected.
    return (item_type == 0 and original_size > 0
            and crc == (zlib.crc32(data[offset + 12:]) ^ 0xffffffff))


def yay_default_builddir(home):
    config = os.environ.get("XDG_CONFIG_HOME") or str(home / ".config")
    cache = os.environ.get("XDG_CACHE_HOME") or str(home / ".cache")
    target = str(home / ".cache/yay")
    if not os.path.isabs(config) or not os.path.isabs(cache):
        return False  # Yay accepts relative XDG values; do not guess its cwd.
    if any(os.path.lexists(Path(root) / "yay/init.lua") for root in {config, str(home / ".config")}):
        return False  # Never load executable Yay settings.
    if os.environ.get("AURDEST"):
        return os.environ["AURDEST"].rstrip("/") == target
    for root in dict.fromkeys((Path(config), home / ".config")):
        try:
            fd = os.open(root / "yay/config.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            continue
        with os.fdopen(fd, "rb") as stream:
            details = os.fstat(stream.fileno())
            if not stat.S_ISREG(details.st_mode) or details.st_size > 65536:
                return False
            settings = json.loads(stream.read(65537))
            if not isinstance(settings, dict):
                return False
            builddirs = [value for key, value in settings.items() if key.lower() == "builddir"]
            if len(builddirs) > 1:
                return False
            builddir = builddirs[0] if builddirs else target
        return builddir in (target, target + "/", "~/.cache/yay", "$HOME/.cache/yay", "${HOME}/.cache/yay")
    return str(Path(cache) / "yay") == target


def metadata_values(data, keys):
    result = {}
    for line in data.splitlines():
        key, separator, value = line.partition(b" = ")
        if separator and key in keys:
            if key in result:
                return {}
            result[key] = value
    return result


def package_archive(directory, name, expected, container, pkgbase, match):
    entry = regular_file(name, directory, expected)
    if entry is None:
        return None
    with entry:
        fd = entry.fileno()
        before = os.fstat(fd)
        archive = f"/proc/self/fd/{fd}"
        try:
            build = bounded_command(["/usr/bin/bsdtar", "-xOf", archive,
                                     "--fast-read", ".BUILDINFO"], descriptors=(fd,))
            info = bounded_command(["/usr/bin/bsdtar", "-xOf", archive,
                                    "--fast-read", ".PKGINFO"], descriptors=(fd,))
            members = bounded_command(["/usr/bin/bsdtar", "-tf", archive], limit=1048576,
                                      descriptors=(fd,)).splitlines()
        except ValueError:
            return None
        if identity(os.fstat(fd)) != identity(before):
            raise ValueError("package archive changed")
    package, version, arch = match.groups()
    fields = {b"pkgname": package, b"pkgbase": pkgbase, b"pkgver": version}
    info_expected = {**fields, b"arch": arch}
    build_expected = {**fields, b"pkgarch": arch, b"format": b"2",
                      b"startdir": container, b"buildtool": b"makepkg"}
    if (all(members.count(key) == 1 for key in (b".MTREE", b".PKGINFO", b".BUILDINFO"))
            and metadata_values(info, info_expected) == info_expected
            and metadata_values(build, build_expected) == build_expected):
        return identity(before)
    return None


def yay_git(container, *args):
    return bounded_command([*YAY_GIT, *args], env=YAY_GIT_ENV, cwd=os.fsdecode(container))


def yay_ignored_logs(container, names):
    # The logs are direct children. Only the checkout's top-level .gitignore
    # is consulted: do not pass --exclude-standard or load other ignore files.
    output = yay_git(container, "ls-files", "-z", "--others", "--ignored",
                     "--exclude-per-directory=.gitignore", "--", *names)
    return set(output.split(b"\0"))


def yay_ignore_snapshot(directory):
    try:
        observed = os.stat(".gitignore", dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(observed.st_mode) or observed.st_size > 65536:
        return None
    entry = regular_file(".gitignore", directory, identity(observed)[:4])
    if entry is None:
        return None
    with entry:
        contents = entry.read(65537)
        if len(contents) != observed.st_size or identity(os.fstat(entry.fileno())) != identity(observed):
            raise ValueError("ignore rules changed while reading")
    return [*identity(observed), hashlib.sha256(contents).hexdigest()]


def yay_log_pattern(pkgbase):
    return re.compile(re.escape(pkgbase) + rb"-([A-Za-z0-9._+:]+-[0-9]+(?:\.[0-9]+)?)-"
                      rb"x86_64-(?:prepare|build|check|package(?:_[A-Za-z0-9@._+-]+)?)"
                      rb"\.log\.[1-9][0-9]{0,5}")


def yay_candidates(container, directory, entries, names, evidence, *, logs_only=False):
    home = Path(os.fsdecode(container)).parents[2]
    if not yay_default_builddir(home):
        raise ValueError("unsupported Yay build directory")
    pkgbase = container.rsplit(b"/", 1)[-1]
    if not re.fullmatch(PACKAGE_BASE, pkgbase) or pkgbase.startswith((b".", b"-")):
        return set()
    origin = yay_git(container, "config", "--file", ".git/config", "--no-includes",
                     "--get-all", "remote.origin.url")
    if origin != b"https://aur.archlinux.org/" + pkgbase + b".git\n":
        return set()
    if yay_git(container, "rev-parse", "--shared-index-path"):
        raise ValueError("unsupported split index")
    tracked = set(yay_git(container, "ls-files", "-z", "--cached").split(b"\0"))

    packages = {}
    builds = {}
    snapshots = {}
    attempted = 0
    for name, expected in entries.items():
        match = PACKAGE_ARCHIVE.fullmatch(name)
        if match and name not in tracked:
            attempted += 1
            if attempted > 128:
                raise ValueError("archive verification limit")
            snapshot = package_archive(directory, name, expected, container, pkgbase, match)
            if snapshot is not None:
                packages.setdefault((match[1], match[3]), []).append((match[2], name))
                builds.setdefault(match[2], []).append(name)
                snapshots[os.fsdecode(name)] = snapshot

    @functools.lru_cache(maxsize=1024)
    def compare(left, right):
        result = bounded_command(["/usr/bin/vercmp", left, right], limit=8)
        if result not in {b"-1\n", b"0\n", b"1\n"}:
            raise ValueError("invalid vercmp output")
        return int(result)

    retention = {}
    retained = {}
    for group in (() if logs_only else packages.values()):
        newer = []
        removals = set()
        for version, name in sorted(group, key=functools.cmp_to_key(
                lambda left, right: compare(left[0], right[0])), reverse=True):
            if len(newer) == 3 and compare(newer[-1][0], version) > 0 and name + b".sig" not in names:
                removals.add(name)
            if len(newer) < 3 and (not newer or compare(newer[-1][0], version) != 0):
                newer.append((version, name))
        if removals:
            key = os.fsdecode(newer[0][1])
            retained[key] = [os.fsdecode(name) for _, name in group if name not in removals]
            retention.update((os.fsdecode(name), key) for name in removals)

    # Rotated logs no longer receive makepkg output. Require the generated
    # filename for a verified build and an explicit repository ignore rule.
    log_pattern = yay_log_pattern(pkgbase)
    log_builds = {}
    for name in entries.keys() - tracked:
        match = log_pattern.fullmatch(name)
        if match and match[1] in builds:
            log_builds[name] = builds[match[1]]
    logs = {}
    ignore = yay_ignore_snapshot(directory) if log_builds else None
    if ignore is not None:
        for name in yay_ignored_logs(container, sorted(log_builds)).intersection(log_builds):
            entry = regular_file(name, directory, entries[name])
            if entry is not None:
                entry.close()
                # Prefer evidence that will still exist after cleanup.
                archive = next((archive for archive in log_builds[name]
                                if os.fsdecode(archive) not in retention), log_builds[name][0])
                logs[os.fsdecode(name)] = os.fsdecode(archive)
        if yay_ignore_snapshot(directory) != ignore:
            raise ValueError("ignore rules changed during review")
    evidence.update(retention=retention, retained=retained, logs=logs, archives=snapshots, ignore=ignore)
    return {os.fsencode(name) for name in retention.keys() | logs.keys()}


def yay_recheck(container, scratch, entry, removed):
    with open(Path(scratch) / "yay-evidence", "rb") as stream:
        raw = stream.read(MAX_RECORDS_BYTES + 1)
    if len(raw) > MAX_RECORDS_BYTES:
        return False
    evidence = json.loads(raw)
    directory = os.open(container, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        observed = os.fstat(directory)
        if (list(identity(observed)[:2]) != evidence["directory"]
                or observed.st_uid != os.geteuid() or observed.st_mode & 0o022):
            return False

        def archive_matches(name):
            observed = os.stat(name, dir_fd=directory, follow_symlinks=False)
            return list(identity(observed)) == evidence["archives"][name]

        # The retained inventory for this package/architecture includes the
        # three distinct, strictly newer versions. It excludes every planned
        # removal, so successful earlier unlinks cannot invalidate it.
        if entry in evidence["retention"]:
            group = evidence["retention"][entry]
            return all(archive_matches(name) for name in evidence["retained"][group])
        archive = evidence["logs"][entry]
        if archive in removed:
            # An earlier successful unlink can account for the missing build
            # archive, but never for a new file re-created under its name.
            if archive not in evidence["retention"]:
                return False
            try:
                os.stat(archive, dir_fd=directory, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                return False
        elif not archive_matches(archive):
            return False
        ignored = yay_ignored_logs(container, [os.fsencode(entry)])
        return os.fsencode(entry) in ignored and yay_ignore_snapshot(directory) == evidence["ignore"]
    finally:
        os.close(directory)


def mise_versions_cache(data):
    # The supported cache encodes a MessagePack array of remote-version
    # records in zlib. Recognize only the observed schema, not arbitrary data.
    decoder = zlib.decompressobj()
    try:
        payload = decoder.decompress(data, MAX_FILE_BYTES + 1)
    except zlib.error:
        return False
    if not payload or len(payload) > MAX_FILE_BYTES or not decoder.eof or decoder.unused_data:
        return False
    if payload[0] == 0xDC and len(payload) >= 3:
        count, offset = int.from_bytes(payload[1:3], "big"), 3
    elif 0x91 <= payload[0] <= 0x9F:
        count, offset = payload[0] & 0x0F, 1
    else:
        return False
    for _ in range(count):
        match = VERSION_RECORD.match(payload, offset)
        if (not match or len(match[2]) != match[1][0] - 0xA0
                or (match[3] and len(match[4]) != match[3][0] - 0xA0)):
            return False
        offset = match.end()
    return count > 0 and offset == len(payload)


def mise_candidates(container, directory, entries, scratch):
    tool = container.rsplit(b"/", 1)[-1]
    if tool not in MISE_TOOLS:
        return set()
    atimes = {}
    budget = MAX_VALIDATION_BYTES
    for name, expected in entries.items():
        if not REMOTE_VERSIONS.fullmatch(name) or not 0 < expected[2] <= MAX_FILE_BYTES:
            continue
        entry = regular_file(name, directory, expected, noatime=True)
        if entry is None:
            continue
        with entry:
            before = os.fstat(entry.fileno())
            budget -= before.st_size + MAX_FILE_BYTES
            if budget < 0:
                raise ValueError("metadata verification limit")
            if mise_versions_cache(entry.read(before.st_size)):
                atimes[name] = before.st_atime_ns
            after = os.fstat(entry.fileno())
            if identity(before) != identity(after) or before.st_atime_ns != after.st_atime_ns:
                raise ValueError("metadata changed")
    if not atimes:
        return set()

    # Run native age selection on empty surrogate files. Do not pass the
    # user's real cache, settings, projects or installed tools to Mise.
    with tempfile.TemporaryDirectory(prefix="mise-", dir=scratch) as name:
        root = Path(name).resolve()
        cache = root / "cache"
        bucket = cache / os.fsdecode(tool)
        bucket.mkdir(parents=True)
        for leaf, accessed in atimes.items():
            path = bucket / os.fsdecode(leaf)
            path.touch()
            os.utime(path, ns=(accessed, accessed))
        env = {"PATH": "/usr/bin", "LC_ALL": "C", "HOME": str(root), "TMPDIR": str(root),
               "MISE_CACHE_DIR": str(cache), "MISE_GLOBAL_CONFIG_FILE": str(root / "no-global.toml"),
               "MISE_SYSTEM_CONFIG_FILE": str(root / "no-system.toml"), "MISE_CEILING_PATHS": str(root),
               "MISE_NO_CONFIG": "1", "MISE_OFFLINE": "1", "MISE_CACHE_PRUNE_AGE": "30d"}
        output = bounded_command(["/usr/bin/mise", "--version"], env=env, cwd=root)
        if not output.startswith(b"2026.12.6 linux-x64 "):
            raise ValueError("unsupported Mise version")
        bounded_command(["/usr/bin/mise", "cache", "prune", tool], env=env, cwd=root)
        return {leaf: atimes[leaf] // 1_000_000_000 for leaf in atimes
                if not (bucket / os.fsdecode(leaf)).exists()}


def approved(category, container, records, directory, scratch):
    if category in {"yay", "mise"}:
        direct = {}
        names = set()
        for i in range(0, len(records) - 8, 8):
            kind, dev, ino, size, _, _, links, path = records[i:i + 8]
            parent, _, name = path.rpartition(b"/")
            if parent == container:
                names.add(name)
                if kind in {b"regular file", b"regular empty file"} and links == b"1":
                    direct[name] = (int(dev), int(ino), int(size), 1)
        if category == "yay":
            evidence = {"directory": identity(os.fstat(directory))[:2]}
            selected = yay_candidates(container, directory, direct, names, evidence)
            with open(Path(scratch) / "yay-evidence", "w", encoding="ascii") as stream:
                json.dump(evidence, stream, sort_keys=True)
        else:
            selected = mise_candidates(container, directory, direct, scratch)
        for name in sorted(selected):
            sys.stdout.buffer.write(container + b"/" + name + b"\0" + str(direct[name][2]).encode() + b"\0")
            if category == "mise":
                sys.stdout.buffer.write(str(selected[name]).encode() + b"\0")
        return
    budget = MAX_VALIDATION_BYTES

    def spend(size):
        nonlocal budget
        budget -= size
        if budget < 0:
            raise ValueError("cache validation budget exceeded")

    pattern = {"thumbnails": THUMBNAIL_NAME, "fontconfig": FONTCONFIG_NAME, "mesa": MESA_NAME}[category]
    side = THUMBNAIL_SIDE[container.rsplit(b"/", 1)[-1].decode()] if category == "thumbnails" else None
    for i in range(0, len(records) - 8, 8):  # The final record is the container.
        kind, dev, ino, size, _, _, links, path = records[i:i + 8]
        parent, _, name = path.rpartition(b"/")
        if parent != container or kind != b"regular file" or links != b"1":
            continue
        size_bytes = int(size)
        if not pattern.fullmatch(name) or size_bytes > MAX_FILE_BYTES:
            continue
        if qualified(category, side, name, directory, (int(dev), int(ino), size_bytes, 1), spend):
            sys.stdout.buffer.write(path + b"\0" + size + b"\0")


def scan_leaves(container, directory, records, scratch, category, boundary, device, refusal, count):
    """Review independent leaves using one manifest and an open parent directory."""
    entries = {}
    rows = []
    hidden = count - (len(records) // 8 - 1)
    if hidden < 0:
        raise ValueError("unexpected cache manifest length")
    reason = {"thumbnails": "thumbnail_unverified", "fontconfig": "fontconfig_unverified",
              "mesa": "mesa_unverified", "mise": "mise_no_candidates"}[category]
    for i in range(0, len(records) - 8, 8):
        fields = records[i:i + 8]
        kind, dev, ino, size, _, _, links, path = fields
        parent, _, name = path.rpartition(b"/")
        if parent != container or dev != device:
            raise ValueError("unexpected cache path or device")
        try:
            text = path.decode("utf-8")
        except UnicodeDecodeError:
            hidden += 1
            continue
        if len(path) > 1024 or re.search(r"[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]", text):
            hidden += 1
            continue
        size_bytes = int(size)
        row = {"path": text, "size": size_bytes if kind in {b"regular file", b"regular empty file",
                                                           b"symbolic link"} and size_bytes < 10**15 else None,
               "ino": "0", "tree": "", "eligibility": "inspect-only", "reason_code": refusal or reason,
               "cache_type": category, "excluded_size_bytes": None}
        rows.append(row)
        if not refusal and kind == b"regular file" and links == b"1" and 0 < size_bytes <= MAX_FILE_BYTES:
            entries[name] = (fields, row, (int(dev), int(ino), size_bytes, 1))

    selected = {}
    if category == "mise":
        # Keep each native age check within the verifier's existing budget.
        names = [name for name in entries if REMOTE_VERSIONS.fullmatch(name)]
        for offset in range(0, len(names), 8):
            chunk = {name: entries[name][2] for name in names[offset:offset + 8]}
            try:
                selected.update(mise_candidates(container, directory, chunk, scratch))
            except (OSError, ValueError):
                for name in chunk:
                    entries[name][1]["reason_code"] = "developer_check_unavailable"
    else:
        pattern = {"thumbnails": THUMBNAIL_NAME, "fontconfig": FONTCONFIG_NAME, "mesa": MESA_NAME}[category]
        side = THUMBNAIL_SIDE[os.fsdecode(container.rsplit(b"/", 1)[-1])] if category == "thumbnails" else None
        for name, (_, row, expected) in entries.items():
            if not pattern.fullmatch(name):
                continue
            try:
                # The input and decode size are already capped per leaf.
                if qualified(category, side, name, directory, expected, lambda _: None):
                    selected[name] = 1
            except (OSError, ValueError):
                row["reason_code"] = "unverifiable_tree"

    total = 0
    for name, atime in selected.items():
        fields, row, _ = entries[name]
        mark_cache_candidate(row, fields, container, boundary, category, atime)
        total += row["size"]
    return total, hidden, rows


def mark_cache_candidate(row, fields, container, boundary, category, atime=1):
    digest = hashlib.sha256(b"\0".join(fields) + b"\0").hexdigest().encode()
    metadata = f"{category}:{atime}".encode()
    token = hashlib.sha256(b"\0".join((b"review-boundary-v1", b"cache", container,
                                      boundary, digest, metadata, b""))).hexdigest()
    row.update(ino=fields[2].decode(), tree=token, eligibility="eligible", reason_code="reviewed")


def stat_time(nanoseconds):
    seconds, fraction = divmod(nanoseconds, 10**9)
    return (time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(seconds)) + f".{fraction:09d} +0000").encode()


DIRECTORY_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
PRIVATE_NAMES = re.compile(
    rb"(^|[._ -])(credentials?|secrets?|tokens?|passwords?|cookies?|preferences?|config|keyrings?|"
    rb"local storage|indexeddb|session storage|login data|history|bookmarks|wallet|persistent)([._ -]|$)|"
    rb"\.(pem|key|p12|kdbx|sqlite|sqlite3)(-(wal|shm))?$", re.I)


def directory_record(info):
    return f"directory:{info.st_dev}:{info.st_ino}:{info.st_uid}".encode()


def mount_id(directory):
    with open(f"/proc/self/fdinfo/{directory}", "rb") as info:
        return next(line.split()[1] for line in info if line.startswith(b"mnt_id:"))


def checked_directory(name, parent, device, mount):
    directory = os.open(name, DIRECTORY_FLAGS, dir_fd=parent)
    info = os.fstat(directory)
    if (info.st_dev == device and info.st_uid == os.geteuid()
            and not info.st_mode & 0o022 and mount_id(directory) == mount):
        return directory
    os.close(directory)
    raise ValueError("unsafe cache directory")


def cache_tree(directory, device, mount, budget, depth=0):
    """Build a metadata-only snapshot; no links, special files or private data."""
    if depth > 48:
        raise ValueError("cache depth limit")
    before = identity(os.fstat(directory))
    children = {}
    size = 0
    with os.scandir(directory) as entries:
        for entry in entries:
            budget[0] -= 1
            name = os.fsencode(entry.name)
            info = entry.stat(follow_symlinks=False)
            if (budget[0] < 0 or info.st_dev != device or info.st_uid != os.geteuid()
                    or info.st_mode & 0o022 or PRIVATE_NAMES.search(name)):
                raise ValueError("unsafe cache entry")
            if stat.S_ISDIR(info.st_mode):
                child = checked_directory(name, directory, device, mount)
                try:
                    nested = cache_tree(child, device, mount, budget, depth + 1)
                finally:
                    os.close(child)
                if nested[0] != identity(info):
                    raise ValueError("cache directory changed")
                children[name] = nested
                size += nested[1]
            elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                children[name] = (identity(info), info.st_size, None)
                size += info.st_size
            else:
                raise ValueError("unsupported cache entry")
    if before != identity(os.fstat(directory)) or size >= 10**15:
        raise ValueError("cache directory changed")
    return before, size, children


def cache_tree_token(path, boundary, tree, evidence=b""):
    digest = hashlib.sha256(b"application-cache-v1\0" + path + b"\0" + boundary + b"\0")

    def add(node):
        details, _, children = node
        digest.update(b":".join(str(value).encode() for value in details) + b"\0")
        if children is not None:
            for name, entry in sorted(children.items()):
                digest.update(name + b"\0")
                add(entry)
        digest.update(b"\0")

    add(tree)
    digest.update(evidence)
    return digest.hexdigest()


def cache_file_node(info, device):
    if (not stat.S_ISREG(info.st_mode) or info.st_dev != device or info.st_uid != os.geteuid()
            or info.st_mode & 0o022 or info.st_nlink != 1 or info.st_size >= 10**15):
        raise ValueError("unsafe cache file")
    return identity(info), info.st_size, None


def yay_tracked(directory):
    base = f"/proc/self/fd/{directory}"
    index = os.stat(".git/index", dir_fd=directory, follow_symlinks=False)
    git = os.stat(".git", dir_fd=directory, follow_symlinks=False)
    if (not stat.S_ISDIR(git.st_mode) or git.st_uid != os.geteuid() or git.st_mode & 0o022
            or not stat.S_ISREG(index.st_mode) or index.st_uid != os.geteuid() or index.st_mode & 0o022
            or os.path.lexists(base + "/.git/index.lock") or os.path.lexists(base + "/.git/commondir")):
        raise ValueError("unsafe Yay checkout")
    output = bounded_command([*YAY_GIT, "ls-files", "-z", "--cached"], limit=1024 * 1024,
                             env=YAY_GIT_ENV, cwd=base, descriptors=(directory,))
    if identity(os.stat(".git/index", dir_fd=directory, follow_symlinks=False)) != identity(index):
        raise ValueError("Yay index changed")
    return set(output.split(b"\0"))


def yay_log_evidence(container, directory, device):
    """Bind reviewed logs to existing makepkg archives and checkout ignore rules."""
    pattern = yay_log_pattern(container.rsplit(b"/", 1)[-1])
    entries = {}
    # A separate open preserves the position of the caller's directory iterator.
    scan_fd = os.open(b".", DIRECTORY_FLAGS, dir_fd=directory)
    try:
        with os.scandir(scan_fd) as listing:
            for entry in listing:
                name = os.fsencode(entry.name)
                if not (pattern.fullmatch(name) or PACKAGE_ARCHIVE.fullmatch(name)):
                    continue
                try:
                    info = entry.stat(follow_symlinks=False)
                    node = cache_file_node(info, device)
                except (OSError, ValueError):
                    continue
                entries[name] = node[0][:4]
                if len(entries) > 2048:
                    raise ValueError("Yay output limit")
    finally:
        os.close(scan_fd)
    if not any(pattern.fullmatch(name) for name in entries):
        return {}
    config = os.stat(".git/config", dir_fd=directory, follow_symlinks=False)
    cache_file_node(config, device)
    evidence = {}
    selected = yay_candidates(container, directory, entries, entries.keys(), evidence, logs_only=True)
    return {name: json.dumps([evidence["ignore"], evidence["logs"][os.fsdecode(name)],
                              evidence["archives"][evidence["logs"][os.fsdecode(name)]]]).encode()
            for name in selected}


def clean_app_cache(root, path, device, allowed, boundary, size, ino, token):
    relative = path.removeprefix(root + b"/")
    parts = relative.split(b"/")
    if relative == path or not allowed.fullmatch(relative) or any(p in {b"", b".", b".."} for p in parts):
        return "skipped unknown_cache 0"
    changed = "skipped snapshot_changed 0"
    with open("/proc/self/mountinfo", "rb") as stream:
        mounts = stream.read()
    descriptors = []
    removed = removed_bytes = 0
    evidence = b""
    try:
        directory = os.open(root, DIRECTORY_FLAGS)
        descriptors.append(directory)
        mount = mount_id(directory)
        for name in parts[:-1]:
            directory = checked_directory(name, directory, device, mount)
            descriptors.append(directory)
        parent = directory
        ancestors = [directory_record(os.fstat(fd)) for fd in reversed(descriptors)]
        if ancestors != boundary.split(b"\n")[:len(ancestors)]:
            return changed
        leaf = parts[-1]
        observed = os.stat(leaf, dir_fd=parent, follow_symlinks=False)
        file_output = parts[0] == b"yay" or (parts[0] == b"mise" and leaf != b"downloads-cas")
        if file_output:
            if parts[0] == b"yay":
                if leaf in yay_tracked(parent):
                    return changed
                if ROTATED_LOG_SUFFIX.search(leaf):
                    evidence = yay_log_evidence(path.rsplit(b"/", 1)[0], parent, device).get(leaf)
                    if evidence is None:
                        return "skipped yay_log_eligibility_changed 0"
            tree = cache_file_node(observed, device)
        else:
            directory = checked_directory(leaf, parent, device, mount)
            descriptors.append(directory)
            tree = cache_tree(directory, device, mount, [100000])
        if (tree[1] != size or tree[0][1] != ino or cache_tree_token(path, boundary, tree, evidence) != token):
            return changed
        with open("/proc/self/mountinfo", "rb") as stream:
            if stream.read() != mounts:
                return changed

        def remove(folder, parent_path, name, node):
            nonlocal removed, removed_bytes
            details, size, children = node
            if os.readlink(f"/proc/self/fd/{folder}".encode()) != parent_path:
                raise ValueError("cache parent moved")
            if identity(os.stat(name, dir_fd=folder, follow_symlinks=False)) != details:
                raise ValueError("cache entry changed")
            if children is None:
                os.unlink(name, dir_fd=folder)
                removed_bytes += size
            else:
                child = checked_directory(name, folder, device, mount)
                try:
                    if identity(os.fstat(child)) != details:
                        raise ValueError("cache directory changed")
                    for leaf, entry in children.items():
                        remove(child, parent_path + b"/" + name, leaf, entry)
                    if identity(os.stat(name, dir_fd=folder, follow_symlinks=False))[:2] != details[:2]:
                        raise ValueError("cache directory replaced")
                    os.rmdir(name, dir_fd=folder)
                finally:
                    os.close(child)
            removed += 1

        remove(parent, path.rsplit(b"/", 1)[0], parts[-1], tree)
        return f"removed none {removed_bytes}"
    except (OSError, ValueError):
        return f"partial entry_changed_or_removal_failed {removed_bytes}" if removed else changed
    finally:
        for fd in reversed(descriptors):
            os.close(fd)


def scan_user_cache(root, boundary, device, refusal, limit, parents, allowed, scope):
    """Review cache paths and metadata without decoding their contents."""
    usage = {}
    for record in sys.stdin.buffer.read(16 * 1024 * 1024 + 1).split(b"\0"):
        size, sep, path = record.partition(b"\t")
        if sep and size.isdigit() and len(size) <= 15:
            usage[path] = int(size)
    rows = []
    hidden = total = 0

    def walk(directory, container, records):
        nonlocal hidden, total
        tracked = None
        reviewed_logs = None
        with os.scandir(directory) as entries:
            for entry in entries:
                if len(rows) + hidden >= limit:
                    raise ValueError("cache listing limit")
                name = os.fsencode(entry.name)
                path = container + b"/" + name
                if container == root and ((scope == "user" and name in {b"yay", b"mise"})
                                          or (scope != "user" and name != scope.encode())):
                    continue
                try:
                    text = path.decode()
                    details = entry.stat(follow_symlinks=False)
                except (UnicodeDecodeError, FileNotFoundError):
                    hidden += 1
                    continue
                if len(path) > 1024 or re.search(r"[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]", text):
                    hidden += 1
                    continue
                if details.st_dev != device:
                    raise ValueError("cache device changed")
                relative = path[len(root) + 1:]
                reason = "protected_cache" if relative in {b"omarchy", b"quickshell"} else "unknown_cache"
                row = {"path": text, "size": usage.get(path), "ino": "0", "tree": "",
                       "eligibility": "inspect-only", "reason_code": reason,
                       "cache_type": "", "excluded_size_bytes": None}
                matches = bool(allowed.fullmatch(relative))
                is_file = matches and (scope == "yay" or (scope == "mise" and name != b"downloads-cas"))
                is_group = matches and not is_file
                if not refusal and is_file:
                    try:
                        tree = cache_file_node(details, device)
                        evidence = b""
                        if scope == "yay":
                            if tracked is None:
                                try:
                                    tracked = yay_tracked(directory)
                                except (OSError, ValueError):
                                    tracked = False
                            if tracked is False or name in tracked:
                                raise ValueError("Yay output is tracked or cannot be verified")
                            if ROTATED_LOG_SUFFIX.search(name):
                                if reviewed_logs is None:
                                    try:
                                        reviewed_logs = yay_log_evidence(container, directory, device)
                                    except (OSError, ValueError):
                                        reviewed_logs = {}
                                evidence = reviewed_logs.get(name)
                                if evidence is None:
                                    raise ValueError("Yay log could not be tied to a build")
                        row.update(size=tree[1], ino=str(details.st_ino),
                                   tree=cache_tree_token(path, records, tree, evidence), eligibility="eligible",
                                   reason_code="reviewed", cache_type="yayOutput" if scope == "yay" else "miseDownloads")
                        total += tree[1]
                    except (OSError, ValueError):
                        row["reason_code"] = "unsafe_cache_group"
                elif not refusal and stat.S_ISDIR(details.st_mode) and (is_group or parents.fullmatch(relative)
                                                                        or relative == b"fontconfig"):
                    try:
                        child = checked_directory(name, directory, device, mount)
                        try:
                            info = os.fstat(child)
                            if identity(info) != identity(details):
                                raise ValueError("cache directory changed")
                            if relative == b"fontconfig":
                                scan_fonts(child, path, directory_record(info) + b"\n" + records)
                                continue
                            if not is_group:
                                walk(child, path, directory_record(info) + b"\n" + records)
                                continue
                            tree = cache_tree(child, device, mount, [100000])
                            if tree[1]:
                                row.update(size=tree[1], ino=str(info.st_ino),
                                           tree=cache_tree_token(path, records, tree), eligibility="eligible",
                                           reason_code="reviewed",
                                           cache_type="miseDownloads" if scope == "mise" else "application")
                                total += tree[1]
                        finally:
                            os.close(child)
                    except (OSError, ValueError):
                        row["reason_code"] = "unsafe_cache_group"
                if stat.S_ISREG(details.st_mode) or stat.S_ISLNK(details.st_mode):
                    row["size"] = details.st_size
                rows.append(row)

    def scan_fonts(directory, container, records):
        nonlocal total
        with os.scandir(directory) as entries:
            for entry in entries:
                if len(rows) >= limit:
                    raise ValueError("cache listing limit")
                name = os.fsencode(entry.name)
                if not FONTCONFIG_NAME.fullmatch(name):
                    continue
                try:
                    details = entry.stat(follow_symlinks=False)
                    if (not stat.S_ISREG(details.st_mode) or details.st_dev != device or details.st_nlink != 1
                            or not 0 < details.st_size <= MAX_FILE_BYTES or not qualified(
                                "fontconfig", None, name, directory, identity(details)[:4], lambda _: None)):
                        continue
                except OSError:
                    continue
                path = container + b"/" + name
                size = details.st_size
                fields = (b"regular file", str(device).encode(), str(details.st_ino).encode(),
                          str(size).encode(), stat_time(details.st_mtime_ns), stat_time(details.st_ctime_ns), b"1", path)
                row = {"path": path.decode(), "size": size, "cache_type": "fontconfig", "excluded_size_bytes": None}
                mark_cache_candidate(row, fields, container, records, "fontconfig")
                rows.append(row)
                total += size

    directory = os.open(root, DIRECTORY_FLAGS)
    try:
        details = os.fstat(directory)
        if directory_record(details) != boundary.partition(b"\n")[0] or details.st_dev != device:
            raise ValueError("cache root changed")
        if details.st_uid != os.geteuid() or details.st_mode & 0o022:
            refusal = "unsafe_cache_group"
        mount = mount_id(directory)
        walk(directory, root, boundary)
    finally:
        os.close(directory)
    print(total, hidden)
    print(json.dumps(rows, separators=(",", ":"))[1:-1])


def main():
    category, container = sys.argv[1], os.fsencode(sys.argv[2])
    if category == "yay-recheck":
        return 0 if yay_recheck(container, sys.argv[3], sys.argv[4], sys.argv[5:]) else 1
    if category == "scan-user":
        boundary, device, refusal, limit, parents, allowed, scope = sys.argv[3:]
        scan_user_cache(container, os.fsencode(boundary), int(device), refusal, int(limit),
                        re.compile(os.fsencode(parents)), re.compile(os.fsencode(allowed)), scope)
        return 0
    if category == "clean-app":
        path, device, allowed, boundary, size, ino, token = sys.argv[3:]
        print(clean_app_cache(container, os.fsencode(path), int(device), re.compile(os.fsencode(allowed)),
                              os.fsencode(boundary), int(size), int(ino), token))
        return 0
    bulk = category == "scan-leaves"
    limit = 32 * 1024 * 1024 if bulk else MAX_RECORDS_BYTES
    raw = sys.stdin.buffer.read(limit + 1)
    if len(raw) > limit or not raw.endswith(b"\0"):
        return 1
    records = raw[:-1].split(b"\0")
    if len(records) % 8 or records[-8] != b"directory" or records[-1] != container:
        return 1
    directory = os.open(container, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        before = os.fstat(directory)
        if (before.st_dev, before.st_ino) != (int(records[-7]), int(records[-6])):
            return 1
        unsafe = before.st_uid != os.geteuid() or before.st_mode & 0o022
        if bulk:
            kind, boundary, device, refusal, count = sys.argv[4:]
            total, hidden, rows = scan_leaves(container, directory, records, sys.argv[3], kind,
                                              os.fsencode(boundary), device.encode(),
                                              "unsafe_cache_group" if unsafe else refusal, int(count))
        elif unsafe:
            return 1
        else:
            approved(category, container, records, directory, sys.argv[3])
        if identity(os.fstat(directory)) != identity(before):
            return 1
        if bulk:
            print(total, hidden)
            print(json.dumps(rows, separators=(",", ":"))[1:-1])
    finally:
        os.close(directory)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, AttributeError, KeyError):
        sys.exit(1)
