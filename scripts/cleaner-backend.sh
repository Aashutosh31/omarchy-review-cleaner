#!/usr/bin/env bash
# Review Cleaner backend.
#
# Usage:
#   cleaner-backend.sh scan trash v1 <request-id> [page [all]]
#   cleaner-backend.sh scan cache v1 <request-id> [page [user|yay|mise [all]]]
#   cleaner-backend.sh <scan|clean> pacman v1 <request-id> [keep]
#   cleaner-backend.sh <scan|clean> journal v1 <request-id>
#   cleaner-backend.sh clean <trash|cache> v1 <request-id> <path> <size> <inode> <tree> [...]
#
# `scan` is read-only. It reports what a cleanup would remove.
# `clean` is only called after the QML side has shown the candidate paths and
# the user has confirmed. For trash and cache it receives the exact reviewed
# snapshot (path, size, inode, and a fingerprint bound to the reviewed tree,
# the category's directory identities, and, for Trash, the sidecar state)
# and refuses anything that no longer matches. Directories are deleted from a
# verified manifest instead of with `rm -rf`, so entries added after the review
# are never removed.
# It never uses sudo. Filesystem checks are pathname-based, not atomic.
#
# stdout is one JSON object:
#   {"category":"...","size_bytes":N,"items":[{"path":"...","size":N,"ino":"N","tree":"..."},...]}
# stderr carries diagnostics. A non-zero exit means the operation failed.

set -u
set -o pipefail
export LC_ALL=C

if (( EUID == 0 || UID != EUID )); then
  printf 'Refusing to run the backend as root or with a different effective UID.\n' >&2
  exit 1
fi
HOME_DIR="${HOME:-}"
HOME_DIR="${HOME_DIR%/}"
if [[ "$HOME_DIR" != /* || "$HOME_DIR/" == *//* || "$HOME_DIR/" == */./* || "$HOME_DIR/" == */../* ]]; then
  printf 'HOME is not a canonical absolute user directory; refusing to run.\n' >&2
  exit 1
fi

# The reviewed-tree fingerprint needs these; fail loudly rather than silently
# producing an empty fingerprint that could never be confirmed.
for tool in find sort stat sha256sum xargs mktemp unlink flock iconv head timeout; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf '%s is required but was not found.\n' "$tool" >&2
    exit 1
  fi
done

readonly TRASH_FILES="$HOME_DIR/.local/share/Trash/files"
readonly TRASH_INFO="$HOME_DIR/.local/share/Trash/info"
readonly CACHE_ROOT="$HOME_DIR/.cache"
readonly CACHE_FORMAT="${BASH_SOURCE[0]%/*}/cache-format.py"
readonly BROWSER_CACHE_PARENTS='((google-chrome|google-chrome-beta|chromium|BraveSoftware/Brave-Browser|microsoft-edge|vivaldi)(/(Default|Profile [0-9]+|Guest Profile|System Profile))?|Codex(/(Default(/Partitions(/codex-browser-app)?)?|codex-browser-app))?)'
readonly APP_CACHE_PARENTS="($BROWSER_CACHE_PARENTS|BraveSoftware|mozilla(/firefox(/[a-zA-Z0-9][a-zA-Z0-9._ -]*)?)?|pip)"
readonly MISE_CACHE_PATHS='mise/(downloads-cas|(node|python|java|github)/((remote_versions|precompiled|java_metadata_ga)-[0-9a-f]{32}|attestations-[0-9a-f]+-[0-9a-f]{32})\.msgpack\.z)'
readonly YAY_CACHE_OUTPUTS='yay/[a-z0-9@+_-][a-z0-9@._+-]*/([a-z0-9@._+:-]+\.pkg\.tar\.(zst|xz|gz)(\.sig)?|[a-zA-Z0-9@._+:-]+\.log\.[1-9][0-9]{0,5})'
readonly APP_CACHE_PATHS="($BROWSER_CACHE_PARENTS/(Cache|Code Cache|GPUCache|DawnGraphiteCache|DawnWebGPUCache|GrShaderCache|ShaderCache)|mozilla/firefox/[a-zA-Z0-9][a-zA-Z0-9._ -]*/(cache2|startupCache|thumbnails)|pip/(http-v2|wheels)|thumbnails/(normal|large|x-large|xx-large)|mesa_shader_cache|$MISE_CACHE_PATHS|$YAY_CACHE_OUTPUTS)"
readonly APP_CACHE_WALK="($APP_CACHE_PARENTS|thumbnails|mise(/(node|python|java|github))?|yay(/[a-z0-9@+_-][a-z0-9@._+-]*)?)"
declare -Ar CACHE_GROUPS=(
  [thumbnails/normal]=thumbnails [thumbnails/large]=thumbnails
  [thumbnails/x-large]=thumbnails [thumbnails/xx-large]=thumbnails
  [fontconfig]=fontconfig
  [mise/node]=mise [mise/python]=mise
)
readonly CACHE_KNOWLEDGE_FILE="${BASH_SOURCE[0]%/*}/cache-knowledge.json"
readonly YAY_PACKAGE_DIR='^yay/[a-z0-9@_+][a-z0-9@._+-]*$'
readonly PACMAN_HELPER=/usr/libexec/review-cleaner-pacman
readonly PACMAN_PREVIEW="${BASH_SOURCE[0]%/*}/review-cleaner-pacman"
readonly PACMAN_ACTION=/usr/share/polkit-1/actions/org.omarchy.reviewcleaner.pacman.policy
# The widget chooses how many archive versions to keep; the privileged helper
# validates the same range again before it changes the native policy.
readonly PACMAN_MAX_RETENTION=5
# Do not silently fall back to generic pkexec when the reviewed action is absent.
readonly PACMAN_ACTION_SHA=0b8f026c07b4dfa62b35a7db8164412c59376dd265f8ac491e263336c986eb02
readonly PACMAN_HELPER_SHA=780567f0f658ad99ae87c91af9eae70d7cd1b2e0434ccf78be75b38bbee447be
readonly PACMAN_LEGACY_ACTION_SHA=93543d89d89c8236816f1b637bd013dc0dcc6f2b2f22d4fc06498f1cf9d10a7d
readonly PACMAN_LEGACY_SHA=67cc58de25604383406b7e962ba92710dd810908a1dc614aa034f753d41d9b86
# A reviewed list larger than this is almost certainly a mistake or an attempt
# to overflow the argument vector; refuse it rather than deleting at scale.
readonly MAX_REVIEWED_ITEMS=128 MAX_REQUEST_BYTES=65536 MAX_PATH_BYTES=1024
readonly MAX_TREE_ENTRIES=2048 MAX_TREE_PATH_BYTES=1048576 MAX_EXTERNAL_BYTES=131072
readonly MAX_MOUNT_BYTES=1048576
readonly SCAN_PAGE_SIZE=32 MAX_BULK_SCAN_ITEMS=32768 MAX_LIST_BYTES=16777216

TOTAL=0
ITEMS_JSON=""
ITEM_MEMBERS=""
retention=3
pacman_helper_state=""
declare -A counts=([removed]=0 [skipped]=0 [partial]=0 [failed]=0 [uncertain]=0)

usage() {
  cat >&2 <<'EOF'
Usage: cleaner-backend.sh scan  <pacman|journal|trash|cache> v1 <request-id>
       cleaner-backend.sh scan <trash|cache> v1 <request-id> [page]
       cleaner-backend.sh scan <pacman> v1 <request-id> [1-5]
       cleaner-backend.sh clean <pacman|journal> v1 <request-id>
       cleaner-backend.sh clean <pacman> v1 <request-id> [1-5]
       cleaner-backend.sh clean <trash|cache> v1 <request-id> <path> <size> <inode> <tree> [...]
EOF
}

# JSON-escape a path without requiring jq or python. Paths are byte strings on
# Linux, so iterate bytes under the C locale; valid UTF-8 passes through and
# control bytes are escaped.
json_escape() {
  local value=$1
  local out=""
  local char i
  local LC_ALL=C
  for ((i = 0; i < ${#value}; i++)); do
    char=${value:i:1}
    case "$char" in
      '\') out+='\\' ;;
      '"') out+='\"' ;;
      $'\n') out+='\n' ;;
      $'\r') out+='\r' ;;
      $'\t') out+='\t' ;;
      $'\b') out+='\b' ;;
      $'\f') out+='\f' ;;
      *)
        if [[ "$char" < $'\x20' ]]; then
          printf -v char '\\u%04x' "'$char"
        fi
        out+="$char"
        ;;
    esac
  done
  printf '%s' "$out"
}

emit_result() {
  local category=$1
  local total=$2
  local items=$3
  local knowledge=""
  printf '{"protocol_version":1,"request_id":"%s","operation":"scan","category":"%s","completeness":"complete","root_state":"%s","size_bytes":%d,"items":[%s]' \
    "$request_id" "$category" "${root_state:-available}" "$total" "$items"
  printf ',"page":%d,"has_more":%s,"discovered_bytes":%s,"unlisted_entries":%d' \
    "${page:-0}" "${has_more:-false}" "${discovered:-null}" "${unlisted:-0}"
  printf ',"inventory":"%s"' "${inventory:-}"
  if [[ "$category" == cache ]]; then
    # This presentation metadata is read only on Scan and has no role in Clean.
    if [[ -x /usr/bin/python3 && -f "$CACHE_KNOWLEDGE_FILE" && -r "$CACHE_KNOWLEDGE_FILE" ]]; then
      knowledge=$(timeout -k 1 2 /usr/bin/python3 -I -c '
import json, sys
raw = sys.stdin.buffer.read(8193)
if len(raw) > 8192:
    sys.exit(1)
data = json.loads(raw)
if not isinstance(data, dict):
    sys.exit(1)
print(json.dumps(data, separators=(",", ":"), allow_nan=False))
' < "$CACHE_KNOWLEDGE_FILE" 2>/dev/null) || knowledge=""
    fi
    printf ',"cache_registry":%s,"cache_usage":%s' "${knowledge:-"{}"}" "${cache_usage:-null}"
  fi
  printf '}\n'
}

utf8() {
  iconv -f UTF-8 -t UTF-16LE | iconv -f UTF-16LE -t UTF-8
}

displayable_path() {
  # Do not send control or directional override characters through the UI.
  [[ ${#1} -le MAX_PATH_BYTES && ! "$1" =~ [[:cntrl:]] &&
     ! "$1" =~ $'\xc2'[$'\x80'-$'\x9f'] &&
     ! "$1" =~ $'\xe2\x80'[$'\x8e'$'\x8f'$'\xaa'-$'\xae'] &&
     ! "$1" =~ $'\xe2\x81'[$'\xa6'-$'\xa9'] &&
     "$1" != *$'\xd8\x9c'* ]] || return 1
  # Printable ASCII is already valid UTF-8. Only other names need iconv.
  local printable_ascii='^[ -~]*$'
  [[ "$1" =~ $printable_ascii ]] && return 0
  printf '%s' "$1" | utf8 >/dev/null 2>&1
}

add_item() {
  local path=$1
  local size=$2
  local ino=${3:-0}
  local tree=${4:-}
  local eligibility=${5:-inspect-only}
  local reason=${6:-report_only}
  local cache_type=${7:-}
  local excluded_size=${8:-null}
  if [[ "${9:-}" != true ]]; then displayable_path "$path" || return 0; fi
  [[ "$size" == null || "$size" =~ ^(0|[1-9][0-9]{0,14})$ ]] || return 0
  if [[ ! "$tree" =~ ^[0-9a-f]{64}$ ]]; then
    tree=""
  fi
  if [[ -n "$ITEMS_JSON" ]]; then
    ITEMS_JSON+=","
  fi
  ITEMS_JSON+="{\"path\":\"$(json_escape "$path")\",\"size\":$size,\"ino\":\"$ino\",\"tree\":\"$tree\",\"eligibility\":\"$eligibility\",\"reason_code\":\"$reason\""
  if [[ "$category" == cache ]]; then
    ITEMS_JSON+=",\"cache_type\":\"$cache_type\",\"excluded_size_bytes\":$excluded_size"
    if [[ -n "$ITEM_MEMBERS" ]]; then ITEMS_JSON+=",\"members\":[$ITEM_MEMBERS]"; fi
  fi
  ITEMS_JSON+="}"
  if [[ "$size" != null && ( "$category" != cache || "$eligibility" == eligible ) ]]; then
    TOTAL=$((TOTAL + size))
  fi
}

file_size() {
  local kind size
  IFS=: read -r kind size < <(stat --printf='%F:%s\n' -- "$1" 2>/dev/null)
  if [[ ( "$kind" == 'regular file' || "$kind" == 'regular empty file' ) && "$size" =~ ^[0-9]{1,15}$ ]]; then
    printf '%s' "$size"
  else
    printf null
  fi
}

# The roots are derived from HOME, never from the cleanup request. Stat each
# component without following its final symlink, including components above
# HOME. Compare directory identity, not timestamps changed by our own unlinks.
directory_records() {
  LC_ALL=C stat --printf='%F:%d:%i:%u\n' -- "$@" 2>/dev/null
}

read_mount_table() {
  local -n destination=$1
  # read reports EOF on procfs; empty and over-limit snapshots are refused.
  destination=""
  { IFS= read -r -d '' -n "$((MAX_MOUNT_BYTES + 1))" destination < /proc/self/mountinfo; } 2>/dev/null
  [[ "$destination" == *$'\n' && ${#destination} -le MAX_MOUNT_BYTES ]] || return 1
  destination=${destination%$'\n'}
}

acquire_operation_lock() {
  local runtime=/run/user/$EUID lock=/run/user/$EUID/review-cleaner
  local user_record expected actual parent_record mount_line mount_path
  [[ ! -L /run && ! -L /run/user && ! -L "$runtime" ]] || return 1
  user_record=$(stat -c '%F:%d:%i:%u:%a' -- "$runtime" 2>/dev/null) || return 1
  [[ "$user_record" == "directory:"*":$EUID:700" ]] || return 1
  parent_record=$(directory_records / /run /run/user) || return 1
  mkdir -m 700 -- "$lock" 2>/dev/null || [[ -d "$lock" ]] || return 1
  expected=$(stat -c '%F:%d:%i:%u:%a' -- "$lock" 2>/dev/null) || return 1
  local device=${user_record#directory:}
  device=${device%%:*}
  [[ "$expected" == "directory:$device:"*":$EUID:700" ]] || return 1
  read_mount_table mount_line || return 1
  while IFS=' ' read -r _ _ _ _ mount_path _; do
    printf -v mount_path '%b' "$mount_path"
    [[ "$mount_path" != "$lock" ]] || return 1
  done <<< "$mount_line"
  { exec {LOCK_FD}<"$lock"; } 2>/dev/null || return 1
  actual=$(stat -Lc '%F:%d:%i:%u:%a' -- "/proc/$$/fd/$LOCK_FD" 2>/dev/null) || return 1
  [[ "$actual" == "$expected" ]] || return 1
  flock -n -E 75 "$LOCK_FD" || return $?
  [[ $(stat -c '%F:%d:%i:%u:%a' -- "$lock" 2>/dev/null) == "$expected" &&
     $(stat -c '%F:%d:%i:%u:%a' -- "$runtime" 2>/dev/null) == "$user_record" &&
     $(directory_records / /run /run/user) == "$parent_record" ]]
}

capture_boundary() {
  local path=$CATEGORY_ROOT type device inode owner index
  local home_mount="" mount_root mount_point mount_parent id parent dev rest
  local -A devices=()
  BOUNDARY_PATHS=()
  while [[ -n "$path" ]]; do
    BOUNDARY_PATHS+=("$path")
    path=${path%/*}
  done
  BOUNDARY_PATHS+=(/)
  if [[ "$category" == trash ]]; then
    BOUNDARY_PATHS+=("$TRASH_INFO")
  fi
  BOUNDARY_REASON=unsafe_root
  BOUNDARY_RECORDS=$(directory_records "${BOUNDARY_PATHS[@]}") || return 1
  index=0
  while IFS=: read -r type device inode owner; do
    [[ "$type" == directory ]] || return 1
    path=${BOUNDARY_PATHS[index]}
    [[ -x "$path" ]] || return 1
    devices["$path"]=$device
    if [[ "$path" == "$HOME_DIR" ]]; then
      [[ "$owner" == "$EUID" ]] || return 1
      HOME_DEVICE=$device
    fi
    index=$((index + 1))
  done <<< "$BOUNDARY_RECORDS"
  [[ -r "$CATEGORY_ROOT" && ( "$category" != trash || -r "$TRASH_INFO" ) ]] || return 1

  BOUNDARY_REASON=mount_boundary
  read_mount_table MOUNT_SNAPSHOT || return 1
  while IFS=' ' read -r id parent dev mount_root mount_point rest; do
    [[ "$id" =~ ^[0-9]+$ && "$mount_point" == /* && -n "$rest" ]] || return 1
    # mountinfo encodes whitespace and backslashes as octal escapes.
    printf -v mount_point '%b' "$mount_point"
    if [[ "$mount_point" != / && "$HOME_DIR/" == "$mount_point/"* ]]; then
      mount_parent=${mount_point%/*}
      mount_parent=${mount_parent:-/}
      [[ "${devices[$mount_point]}" != "${devices[$mount_parent]}" ]] || return 1
      if [[ "$mount_point" == "$HOME_DIR" ]]; then
        # Allow an ordinary dedicated HOME filesystem, not a subtree bind
        # or a stacked mount at HOME. System mounts above HOME are the anchor.
        [[ -z "$home_mount" && "$mount_root" == / ]] || return 1
        home_mount=$mount_point
      fi
    elif [[ "$mount_point" == "$HOME_DIR/"* ]]; then
      if [[ "$CATEGORY_ROOT/" == "$mount_point/"* || "$mount_point" == "$CATEGORY_ROOT/"* ||
            ( "$category" == trash && ( "$TRASH_INFO/" == "$mount_point/"* || "$mount_point" == "$TRASH_INFO/"* ) ) ]]; then
        return 1
      fi
    fi
  done <<< "$MOUNT_SNAPSHOT"

  for path in "${BOUNDARY_PATHS[@]}"; do
    if [[ "$path" == "$HOME_DIR/"* && "${devices[$path]}" != "$HOME_DEVICE" ]]; then
      return 1
    fi
  done
}

mounts_unchanged() {
  local current
  read_mount_table current && [[ "$current" == "$MOUNT_SNAPSHOT" ]]
}

boundary_is_current() {
  local current
  current=$(directory_records "${BOUNDARY_PATHS[@]}") && [[ "$current" == "$BOUNDARY_RECORDS" ]] &&
    mounts_unchanged
}

report_boundary_refusal() {
  printf 'Refusing %s: %s (unsafe or unverifiable cleanup boundary).\n' "$category" "$1" >&2
  if [[ "$mode" == clean ]]; then
    if [[ "$category" == pacman || "$category" == journal ]]; then
      emit_policy_cleanup refused "$1"
    else
      emit_cleanup refused "$1"
    fi
  else
    printf '{"protocol_version":1,"request_id":"%s","operation":"scan","category":"%s","size_bytes":0,"items":[],"status":"refused","completeness":"unavailable","reason_code":"%s"}\n' \
      "$request_id" "$category" "$1"
  fi
}

category_is_absent() {
  local wanted=$CATEGORY_ROOT current relative component observed
  local category=home CATEGORY_ROOT=$HOME_DIR
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  # Only infer absence below a verified ancestor. Do not classify an aliased,
  # inaccessible, or invalid component as an empty category.
  relative=${wanted#"$HOME_DIR"/}
  while :; do
    current=$CATEGORY_ROOT
    component=${relative%%/*}
    observed=$(stat -c %F -- "$current/$component" 2>&1) || {
      [[ "$observed" == *': No such file or directory' ]] || return 1
      capture_boundary && boundary_is_current || return 1
      if observed=$(stat -c %F -- "$current/$component" 2>&1); then
        return 1
      fi
      [[ "$observed" == *': No such file or directory' ]] && boundary_is_current
      return $?
    }
    [[ "$observed" == directory && "$relative" == */* ]] || return 1
    CATEGORY_ROOT=$current/$component
    relative=${relative#*/}
  done
}

# Linux stat (LC_ALL=C) lets us distinguish ENOENT from other failures. The
# parent has already been verified; a dangling link is a present non-file.
sidecar_state() {
  local info=$TRASH_INFO/${1##*/}.trashinfo identity type device links
  if identity=$(LC_ALL=C TZ=UTC stat --printf='%F:%d:%h:%i:%s:%y:%z' -- "$info" 2>&1); then
    IFS=: read -r type device links _ <<< "$identity"
    [[ ( "$type" == 'regular file' || "$type" == 'regular empty file' ) &&
       "$device" == "$HOME_DEVICE" && "$links" == 1 ]] || return 1
    printf '%s' "$identity"
  elif [[ "$identity" == *': No such file or directory' ]]; then
    printf 'absent'
  else
    return 1
  fi
}

bind_fingerprint() {
  local digest
  digest=$(printf '%s\0' 'review-boundary-v1' "$category" "$CATEGORY_ROOT" \
    "$BOUNDARY_RECORDS" "$1" "$2" | sha256sum) || return 1
  printf '%s' "${digest%% *}"
}

# -xdev does not reject a top-level volume or the mountpoint entry itself.
# Check the device on every emitted name, in addition to the mountinfo guard.
tree_paths() {
  local device path count=0 bytes=0
  local -a depth=()
  if [[ "${2:-}" == direct ]]; then depth=(-maxdepth 1); fi
  device=$(stat -c %d -- "$1" 2>/dev/null) || return 1
  if [[ "$device" != "$HOME_DEVICE" ]]; then
    return 1
  fi
  timeout -k 1 15 find "$1" -xdev "${depth[@]}" -mindepth 0 -printf '%D\0%p\0' 2>/dev/null |
    while IFS= read -r -d '' device && IFS= read -r -d '' path; do
      count=$((count + 1))
      bytes=$((bytes + ${#path} + 1))
      [[ "$device" == "$HOME_DEVICE" ]] || return 1
      (( count <= MAX_TREE_ENTRIES && bytes <= MAX_TREE_PATH_BYTES )) || return 1
      printf '%s\0' "$path"
    done | utf8 2>/dev/null
}

# One stat record per entry, as NUL-separated fields:
#   type, device, inode, size, mtime, ctime, link count, path
# Feeding paths in reverse lexicographic order puts every child before its
# parent, so the same record stream drives both the fingerprint and
# children-first deletion.
stat_records() {
  TZ=UTC timeout -k 1 15 xargs -0 -r stat \
    --printf='%F\0%d\0%i\0%s\0%y\0%z\0%h\0%n\0' -- 2>/dev/null
}

review_tree() {
  local candidate=$1 metadata=$2 records=$3 attempt fp
  local type dev ino size mtime ctime links entry
  tree_reason=unverifiable_tree
  tree_size=0 tree_ino="" tree_token=""
  # Retry transient enumeration/stat races, without changing the bound.
  for attempt in 1 2 3; do
    tree_paths "$candidate" "${4:-}" | sort -zr | stat_records > "$records" && break
    (( attempt < 3 )) || return 1
  done
  while IFS= read -r -d '' type \
    && IFS= read -r -d '' dev \
    && IFS= read -r -d '' ino \
    && IFS= read -r -d '' size \
    && IFS= read -r -d '' mtime \
    && IFS= read -r -d '' ctime \
    && IFS= read -r -d '' links \
    && IFS= read -r -d '' entry; do
    [[ "$dev" == "$HOME_DEVICE" && ( "$entry" == "$candidate" || "$entry" == "$candidate/"* ) ]] || return 1
    case "$type" in
      directory) manifest_dirs["$entry"]="$type:$dev:$ino" ;;
      'regular file'|'regular empty file'|'symbolic link')
        if [[ "$links" != 1 ]]; then
          tree_reason=multiply_linked
          return 1
        fi
        [[ "$size" =~ ^(0|[1-9][0-9]{0,14})$ ]] || return 1
        tree_size=$((tree_size + size))
        (( tree_size <= 999999999999999 )) || return 1
        ;;
      *)
        tree_reason=special_node
        return 1 ;;
    esac
    if [[ "$entry" == "$candidate" ]]; then
      tree_ino=$ino
    fi
  done < "$records"
  [[ -n "$tree_ino" && "$entry" == "$candidate" ]] || return 1
  fp=$(sha256sum < "$records") && tree_token=$(bind_fingerprint "${fp%% *}" "$metadata")
}

bounded_output() {
  local limit=$1 duration=$2
  shift 2
  /usr/bin/timeout -k 1 "$duration" "$@" 2>/dev/null | /usr/bin/head -c "$((limit + 1))"
}

bounded_interactive_output() {
  local limit=$1 duration=$2
  shift 2
  # PolicyKit's text agent reads the controlling terminal. Without
  # --foreground, timeout creates a background process group and the agent
  # stops with SIGTTIN as soon as it reads the password.
  /usr/bin/timeout --foreground -k 1 "$duration" "$@" 2>/dev/null | /usr/bin/head -c "$((limit + 1))"
}

parse_journal_usage() {
  local usage=$1
  local pattern='^Archived and active journals take up ([0-9]+(\.[0-9]+)?)([BKMGTPE]) in the file system\.$'
  [[ "$usage" =~ $pattern ]] || return 1
  awk -v n="${BASH_REMATCH[1]}" -v u="${BASH_REMATCH[3]}" 'BEGIN {
    multiplier = 1
    if (u == "K") multiplier = 1024
    else if (u == "M") multiplier = 1024 * 1024
    else if (u == "G") multiplier = 1024 * 1024 * 1024
    else if (u == "T") multiplier = 1024 * 1024 * 1024 * 1024
    else if (u == "P") multiplier = 1024 * 1024 * 1024 * 1024 * 1024
    else if (u == "E") multiplier = 1024 * 1024 * 1024 * 1024 * 1024 * 1024
    if (n * multiplier > 9007199254740991) exit 1
    printf "%.0f", n * multiplier
  }'
}

journal_total_bytes() {
  local usage
  usage=$(bounded_output "$MAX_EXTERNAL_BYTES" 10 /usr/bin/journalctl --disk-usage) || return 1
  (( ${#usage} <= MAX_EXTERNAL_BYTES )) || return 1
  parse_journal_usage "$usage"
}

trusted_pacman_helper() {
  local records type owner permissions links digest action_digest mounts index=0
  pacman_helper_state=""
  records=$(/usr/bin/stat --printf='%F:%u:%a:%h\n' -- / /usr /usr/libexec /usr/share \
    /usr/share/polkit-1 /usr/share/polkit-1/actions "$PACMAN_HELPER" "$PACMAN_ACTION" 2>/dev/null) ||
    return 1
  while IFS=: read -r type owner permissions links; do
    [[ "$owner" == 0 && "$permissions" =~ ^[0-7]{3,4}$ ]] || return 1
    (( (8#$permissions & 022) == 0 )) || return 1
    if (( index < 6 )); then
      [[ "$type" == directory ]] || return 1
    else
      [[ "$type" == 'regular file' && "$links" == 1 ]] || return 1
    fi
    index=$((index + 1))
  done <<< "$records"
  [[ -x "$PACMAN_HELPER" ]] || return 1
  action_digest=$(/usr/bin/sha256sum < "$PACMAN_ACTION") || return 1
  digest=$(/usr/bin/sha256sum < "$PACMAN_HELPER") || return 1
  if [[ "$digest" == "$PACMAN_HELPER_SHA "* && "$action_digest" == "$PACMAN_ACTION_SHA "* ]]; then
    pacman_helper_state=current
    return 0
  fi
  [[ "$digest" == "$PACMAN_LEGACY_SHA "* && "$action_digest" == "$PACMAN_LEGACY_ACTION_SHA "* ]] &&
    read_mount_table mounts || return 1
  # The already-published helper deliberately refuses mounted caches, and it
  # has a fixed three-version policy with no retention argument.
  awk '$5 ~ /^\/var\/(cache|lib)\/pacman(\/|$)/ { found=1 } END { exit found }' <<< "$mounts" ||
    return 1
  pacman_helper_state=legacy
}

emit_policy_scan() {
  printf '{"protocol_version":1,"request_id":"%s","operation":"scan","category":"%s","mode":"policy","completeness":"complete","policy_ready":%s,"reason_code":"%s","visible_usage_bytes":%s,"candidate_count":%d,"preview_bytes":%s,"size_bytes":0,"items":[%s]' \
    "$request_id" "$category" "$1" "$2" "${3:-null}" "${4:-0}" "${5:-null}" "$ITEMS_JSON"
  if [[ "$category" == pacman ]]; then printf ',"retention_keep":%d' "$retention"; fi
  printf '}\n'
}

scan_pacman() {
  local header path count=0 reason ready=false usage=null size known_sizes=0
  if [[ -d /var/cache/pacman/pkg && ! -L /var/cache/pacman/pkg ]]; then
    # Count visible, direct archive files; private libalpm download
    # directories are outside this read-only estimate.
    usage=$(timeout -k 1 4 find /var/cache/pacman/pkg -maxdepth 1 -type f \
      -name '*.pkg.tar*' -printf '%s\n' 2>/dev/null |
      awk '{ bytes += $1 } END { if (bytes >= 1e15) exit 1; printf "%.0f", bytes }') || usage=null
  fi
  local limit=2097152
  if ! make_workdir; then
    report_boundary_refusal scratch_unavailable
    return 1
  fi
  if ! bounded_output "$limit" 60 /usr/bin/bash "$PACMAN_PREVIEW" preview "$retention" > "$workdir/records"; then
    IFS= read -r reason < "$workdir/records" || reason=preview_unverifiable
    case "$reason" in
      unsupported_configuration|unsupported_paccache|transaction_busy|configuration_changed|scratch_unavailable) ;;
      *) reason=preview_unverifiable ;;
    esac
    emit_policy_scan false "$reason" "$usage"
    return
  fi
  if (( $(stat -c %s "$workdir/records") > limit )); then
    emit_policy_scan false preview_unverifiable "$usage"
    return
  fi
  {
    if ! IFS= read -r -d '' header || [[ "$header" != ready ]]; then
      emit_policy_scan false preview_unverifiable "$usage"
      return
  fi
    while IFS= read -r -d '' path; do
      if [[ "$path" != /var/cache/pacman/pkg/* || "${path#/var/cache/pacman/pkg/}" == */* ]]; then
        ITEMS_JSON=""
        emit_policy_scan false preview_unverifiable "$usage"
        return
      fi
      count=$((count + 1))
      if (( count <= MAX_REVIEWED_ITEMS )); then
        size=$(file_size "$path")
        if [[ "$size" != null ]] && displayable_path "$path"; then known_sizes=$((known_sizes + 1)); fi
        add_item "$path" "$size"
      fi
    done
  } < "$workdir/records"
  if [[ -n "$path" ]]; then
    ITEMS_JSON=""
    emit_policy_scan false preview_unverifiable "$usage"
    return
  fi
  reason=no_candidates
  if (( count > 0 )); then
    reason=helper_unavailable
    if [[ -x /usr/bin/pkexec ]] && trusted_pacman_helper; then
      ready=true reason=ready
      if [[ "$pacman_helper_state" == legacy && "$retention" != 3 ]]; then
        ready=false reason=helper_outdated
      fi
    fi
  fi
  local preview=null
  if (( count <= MAX_REVIEWED_ITEMS && known_sizes == count )); then preview=$TOTAL; fi
  emit_policy_scan "$ready" "$reason" "$usage" "$count" "$preview"
}

scan_journal() {
  local usage ready=false reason=tool_unavailable
  usage=$(journal_total_bytes) || usage=null
  if [[ -x /usr/bin/journalctl && -x /usr/bin/pkexec ]]; then
    ready=true reason=ready
  fi
  emit_policy_scan "$ready" "$reason" "$usage"
}

scan_reviewed() {
  local category=$1 CATEGORY_ROOT=$2
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  local path metadata scan_reason="" count=0 root_state=available
  local has_more=false discovered=null unlisted=0 first=$((page * SCAN_PAGE_SIZE))
  local cache_usage=null inventory=""
  local tree_reason tree_size tree_ino tree_token eligibility
  local finish=$((first + SCAN_PAGE_SIZE)) batch_parent="" batch_type="" parent
  local -a batch=()
  if [[ "$bulk_scan" == true ]]; then finish=$MAX_BULK_SCAN_ITEMS; fi
  local -A manifest_dirs
  if ! capture_boundary; then
    if [[ "$BOUNDARY_REASON" == unsafe_root ]] && category_is_absent; then
      root_state=absent
      discovered=0
      if [[ "$category" == cache ]]; then cache_usage='{"cache":0,"yay":0,"mise":0}'; fi
      emit_result "$category" 0 ""
      return 0
    fi
    report_boundary_refusal "$BOUNDARY_REASON"
    return 1
  fi
  if ! boundary_is_current; then
    report_boundary_refusal root_changed
    return 1
  fi

  if ! make_workdir; then
    report_boundary_refusal scratch_unavailable
    return 1
  fi
  if [[ "$category" == cache && "$scope" != all && "$bulk_scan" == true && "$page" == 0 ]]; then
    scan_user_cache
    return
  fi
  if ! { if [[ "$category" == cache ]]; then cache_scan_paths
         else timeout -k 1 10 find "$CATEGORY_ROOT" -mindepth 1 -maxdepth 1 -print0
         fi; } 2>/dev/null | head -c "$((MAX_LIST_BYTES + 1))" > "$workdir/paths" ||
     (( $(stat -c %s -- "$workdir/paths") > MAX_LIST_BYTES )); then
    report_boundary_refusal enumeration_failed
    return 1
  fi
  if ! timeout -k 1 8 sort -z -o "$workdir/paths" -- "$workdir/paths"; then
    report_boundary_refusal enumeration_failed
    return 1
  fi
  inventory=$(sha256sum < "$workdir/paths") || return 1
  inventory=${inventory%% *}
  # Advisory accounting only. This never establishes deletion eligibility.
  if [[ "$bulk_scan" == true && "$page" != 0 ]]; then
    : # The caller already has the usage estimate from page zero.
  elif [[ "$category" == trash ]]; then
    discovered=$(discovered_size "$CATEGORY_ROOT") || discovered=null
  elif [[ "$scope" == all || "$scope" == user ]]; then
    cache_usage=$(discover_cache_usage) || cache_usage=null
  fi
  while IFS= read -r -d '' path; do
    if [[ "$category" == cache ]]; then path=${path:1}; fi
    count=$((count + 1))
    (( count > first )) || continue
    if (( count > finish )); then
      if [[ "$bulk_scan" == true ]]; then
        report_boundary_refusal enumeration_failed
        return 1
      fi
      has_more=true
      break
    fi
    if [[ "$category" == cache && -x /usr/bin/python3 && -r "$CACHE_FORMAT" ]]; then
      parent=${path%/*}
      if [[ "$parent" != "$batch_parent" ]]; then
        if (( ${#batch[@]} )); then scan_cache_leaves "$batch_type" "$batch_parent" "${batch[@]}" || return 1; fi
        batch=()
        batch_parent=$parent
        batch_type=$(cache_group_type "${parent#"$CACHE_ROOT"/}")
      fi
      case "$batch_type" in
        thumbnails|fontconfig|mesa|mise)
          batch+=("$path")
          continue ;;
      esac
    fi
    if ! boundary_is_current; then
      scan_reason=root_changed
      break
    fi
    if ! displayable_path "$path"; then
      unlisted=$((unlisted + 1))
      continue
    fi
    if [[ "$category" == cache ]]; then
      scan_cache_item "$path"
      continue
    fi
    tree_reason=metadata_unverifiable tree_size=0 tree_ino=0 tree_token="" eligibility=blocked
    manifest_dirs=()
    if metadata=$(sidecar_state "$path") && review_tree "$path" "$metadata" "$workdir/records"; then
      eligibility=eligible
      tree_reason=reviewed
    else
      tree_size=$(discovered_size "$path") || tree_size=null
      tree_ino=0 tree_token=""
    fi
    add_item "$path" "$tree_size" "${tree_ino:-0}" "$tree_token" "$eligibility" "$tree_reason" "" null true
  done < "$workdir/paths"
  if (( ${#batch[@]} )); then scan_cache_leaves "$batch_type" "$batch_parent" "${batch[@]}" || return 1; fi
  if [[ -n "$scan_reason" ]] || ! boundary_is_current; then
    report_boundary_refusal "${scan_reason:-root_changed}"
    return 1
  fi
  emit_result "$category" "$TOTAL" "$ITEMS_JSON"
}

scan_user_cache() {
  local refusal=""
  cache_environment_supported || refusal=unsupported_cache_location
  if [[ "$scope" == user ]]; then
    cache_usage=$(discover_cache_usage) || cache_usage=null
  else
    : > "$workdir/approved"
    if [[ "$scope" == mise ]] && ! MISE_CACHE_PRUNE_AGE= developer_layout_supported mise; then
      refusal=unsupported_cache_location
    fi
  fi
  if ! timeout -k 1 15 /usr/bin/python3 -I "$CACHE_FORMAT" scan-user "$CACHE_ROOT" \
       "$BOUNDARY_RECORDS" "$HOME_DEVICE" "$refusal" "$MAX_BULK_SCAN_ITEMS" "$APP_CACHE_WALK" "$APP_CACHE_PATHS" "$scope" \
       < "$workdir/approved" > "$workdir/records"; then
    report_boundary_refusal enumeration_failed
    return 1
  fi
  if ! boundary_is_current; then
    report_boundary_refusal root_changed
    return 1
  fi
  {
    IFS=' ' read -r TOTAL unlisted
    IFS= read -r ITEMS_JSON || :
  } < "$workdir/records"
  emit_result "$category" "$TOTAL" "$ITEMS_JSON"
}

scan_cache_leaves() {
  local type=$1 container=$2 CATEGORY_ROOT=$2 size hidden rows status=0
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  shift 2
  if ! capture_boundary; then
    report_boundary_refusal "$BOUNDARY_REASON"
    return 1
  fi
  if ! boundary_is_current; then
    report_boundary_refusal root_changed
    return 1
  fi
  # Metadata comes from the same stat format used by Clean. One invocation
  # supplies the whole folder batch, including the directory identity.
  printf '%s\0' "$@" "$container" | stat_records > "$workdir/records" || status=$?
  # xargs returns 123 when individual stat calls fail. The verifier still
  # requires the final directory record and reports missing leaves as unlisted.
  if (( status != 0 && status != 123 )); then
    report_boundary_refusal enumeration_failed
    return 1
  fi
  local reason="" kind owner permissions modes
  if ! cache_environment_supported || ! developer_layout_supported "$type"; then
    reason=unsupported_cache_location
  elif [[ "$type" == mise ]] && ! mise_access_times_supported; then
    reason=mise_atime_unavailable
  else
    modes=$(stat --printf='%F:%u:%a\n' -- "$CACHE_ROOT" "$container" 2>/dev/null) || reason=unsafe_cache_group
    while IFS=: read -r kind owner permissions; do
      if [[ "$kind" != directory || "$owner" != "$EUID" || ! "$permissions" =~ ^[0-7]{3,4}$ ]] ||
         (( (8#$permissions & 022) != 0 )); then
        reason=unsafe_cache_group
        break
      fi
    done <<< "$modes"
  fi
  if ! timeout -k 1 25 /usr/bin/python3 -I "$CACHE_FORMAT" scan-leaves "$container" "$workdir" \
       "$type" "$BOUNDARY_RECORDS" "$HOME_DEVICE" "$reason" "$#" < "$workdir/records" > "$workdir/approved"; then
    report_boundary_refusal enumeration_failed
    return 1
  fi
  if ! boundary_is_current; then
    report_boundary_refusal root_changed
    return 1
  fi
  {
    IFS=' ' read -r size hidden
    IFS= read -r rows || :
  } < "$workdir/approved"
  unlisted=$((unlisted + hidden))
  TOTAL=$((TOTAL + size))
  if [[ -n "$rows" ]]; then ITEMS_JSON+="${ITEMS_JSON:+,}$rows"; fi
}

cache_scan_paths() {
  local path group type bucket priority
  timeout -k 1 15 find "$CACHE_ROOT" -mindepth 1 -maxdepth 1 -print0 2>/dev/null |
    while IFS= read -r -d '' path; do
      if [[ ( "$path" == "$CACHE_ROOT/thumbnails" || "$path" == "$CACHE_ROOT/yay" ||
              "$path" == "$CACHE_ROOT/mise" || "$path" == "$CACHE_ROOT/mesa_shader_cache" ) &&
             -d "$path" && ! -L "$path" && -O "$path" ]]; then
        boundary_is_current || return 1
        timeout -k 1 15 find "$path" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || return 1
      else
        printf '%s\0' "$path"
      fi
    done | while IFS= read -r -d '' group; do
      type=$(cache_group_type "${group#"$CACHE_ROOT"/}")
      bucket=user
      case "${group#"$CACHE_ROOT"/}" in yay/*|yay) bucket=yay ;; mise/*|mise) bucket=mise ;; esac
      [[ "$scope" == all || "$scope" == "$bucket" ]] || continue
      # Put supported groups before inspection-only directories. Within a
      # priority, names sort consistently across pages.
      case "$type" in
        thumbnails|fontconfig|yay|mise) priority=0 ;;
        mesa) priority=1 ;;
        *) priority=2 ;;
      esac
      if [[ "$type" == thumbnails || "$type" == fontconfig || "$type" == mise || "$type" == mesa ]] &&
         [[ -d "$group" && ! -L "$group" && -O "$group" ]] &&
         large_cache_group "$group" "$type"; then
        timeout -k 1 8 find "$group" -mindepth 1 -maxdepth 1 -printf "$priority%p\0" || return 1
      else
        printf '%s%s\0' "$priority" "$group"
      fi
    done
}

discovered_size() {
  local report bytes
  report=$(timeout -k 1 4 du -sbx -- "$1" 2>/dev/null) || return 1
  bytes=${report%%$'\t'*}
  [[ "$bytes" =~ ^(0|[1-9][0-9]{0,14})$ ]] || return 1
  printf '%s' "$bytes"
}

discover_cache_usage() {
  local line path size total= yay=0 mise=0
  # Measure the tree once. Subtract the two immediate child totals from the
  # root total so hard links counted once by du stay counted once in the sum.
  timeout -k 1 5 du -abx -0 --max-depth=1 -- "$CACHE_ROOT" > "$workdir/approved" 2>/dev/null || return 1
  while IFS= read -r -d '' line; do
    size=${line%%$'\t'*}
    path=${line#*$'\t'}
    [[ "$size" =~ ^(0|[1-9][0-9]{0,14})$ && "$line" != "$path" ]] || return 1
    case "$path" in
      "$CACHE_ROOT") total=$size ;;
      "$CACHE_ROOT/yay") yay=$size ;;
      "$CACHE_ROOT/mise") mise=$size ;;
    esac
  done < "$workdir/approved"
  [[ -n "$total" ]] && (( yay + mise <= total )) || return 1
  printf '{"cache":%d,"yay":%d,"mise":%d}' "$((total - yay - mise))" "$yay" "$mise"
}

large_cache_group() {
  local bytes count limit=256
  # Bound logical input as well as per-record verification work. PNG decoding
  # and Mise metadata inspection can cost far more than the on-disk size.
  case "$2:${1##*/}" in
    thumbnails:large) limit=96 ;;
    thumbnails:x-large) limit=32 ;;
    thumbnails:xx-large|mise:*) limit=10 ;;
  esac
  bytes=$(discovered_size "$1") || return 0
  (( bytes > 16 * 1024 * 1024 )) && return 0
  count=$(timeout -k 1 4 find "$1" -printf '.\n' | head -n "$((limit + 1))" | wc -l) || return 0
  (( count > limit ))
}

cache_group_type() {
  case "$1" in
    yay/*) if [[ "$1" =~ $YAY_PACKAGE_DIR ]]; then printf yay; fi ;;
    mesa_shader_cache/*) if [[ "$1" =~ ^mesa_shader_cache/[0-9a-f]{2}$ ]]; then printf mesa; fi ;;
    *) printf '%s' "${CACHE_GROUPS[$1]-}" ;;
  esac
}

cache_leaf_type() {
  local name=$1 dir=${1%/*}
  [[ "$name" != "$dir" && "${name##*/}" != . && "${name##*/}" != .. ]] || return 0
  case "$dir" in
    thumbnails/normal|thumbnails/large|thumbnails/x-large|thumbnails/xx-large) printf thumbnails ;;
    fontconfig) printf fontconfig ;;
    mise/node|mise/python) printf mise ;;
    yay/*) if [[ "$dir" =~ $YAY_PACKAGE_DIR && "$dir" != *'/.' && "$dir" != *'/..' ]]; then printf yay; fi ;;
    mesa_shader_cache/*) if [[ "$dir" =~ ^mesa_shader_cache/[0-9a-f]{2}$ ]]; then printf mesa; fi ;;
  esac
}

cache_policy() {
  cache_type=$(cache_group_type "$1")
  if [[ -z "$cache_type" ]]; then cache_type=$(cache_leaf_type "$1"); fi
  case "$1" in
    omarchy|quickshell) cache_reason=protected_cache ;;
    thumbnails) cache_reason=thumbnail_unverified ;;
    thumbnails/*) cache_reason=thumbnail_layout_unsupported
      [[ -z "$cache_type" ]] || cache_reason=thumbnail_unverified ;;
    fontconfig|fontconfig/*) cache_reason=fontconfig_unverified ;;
    yay/*) cache_reason=yay_no_candidates ;;
    mise/node|mise/python|mise/node/*|mise/python/*) cache_reason=mise_no_candidates ;;
    mise|mise/*) cache_reason=mise_layout_unsupported ;;
    mesa_shader_cache|mesa_shader_cache/*) cache_reason=mesa_unverified ;;
    *) cache_reason=unknown_cache ;;
  esac
}

developer_layout_supported() {
  local path setting
  [[ "$1" == mise ]] || return 0
  [[ -z "${MISE_CACHE_DIR:-}" || "${MISE_CACHE_DIR%/}" == "$CACHE_ROOT/mise" ]] || return 1
  [[ -z "${MISE_CACHE_PRUNE_AGE:-}" || "$MISE_CACHE_PRUNE_AGE" == 30d ]] || return 1
  for setting in MISE_CONFIG_DIR MISE_DATA_DIR MISE_STATE_DIR MISE_INSTALLS_DIR \
                 MISE_INSTALL_STORE_DIR MISE_DOWNLOADS_DIR MISE_PLUGINS_DIR MISE_TASK_CACHE_DIR \
                 MISE_GLOBAL_CONFIG_FILE MISE_SYSTEM_CONFIG_FILE; do
    path=${!setting:-}
    [[ -n "$path" ]] || continue
    path=$(realpath -m -- "$path") || return 1
    [[ "$path" != / && "$path/" != "$CACHE_ROOT/"* && "$CACHE_ROOT/" != "$path/"* ]] || return 1
  done
}

yay_git_records() {
  local git=$1/.git records kind owner permissions links _
  [[ ! -L "$git" && -d "$git" && -O "$git" ]] &&
    [[ ! -e "$git/index.lock" && ! -L "$git/index.lock" &&
       ! -e "$git/commondir" && ! -L "$git/commondir" ]] || return 1
  records=$(stat --printf='%F:%u:%a:%h:%d:%i:%s:%y:%z\n' -- \
    "$git" "$git/index" "$git/config" 2>/dev/null) || return 1
  while IFS=: read -r kind owner permissions links _; do
    [[ "$owner" == "$EUID" && "$permissions" =~ ^[0-7]{3,4}$ ]] || return 1
    (( (8#$permissions & 022) == 0 )) || return 1
    [[ "$kind" == directory || ( "$kind" == 'regular file' && "$links" == 1 ) ]] || return 1
  done <<< "$records"
  [[ -f "$git/index" && ! -L "$git/index" && -f "$git/config" && ! -L "$git/config" ]] || return 1
  printf '%s' "$records"
}

cache_environment_supported() {
  local path cache_home=${XDG_CACHE_HOME:-$CACHE_ROOT}
  # Only the default cache location is reviewed. Do not confuse a custom
  # configuration, state or data location overlapping it with disposable cache.
  [[ "$cache_home" != /* || "${cache_home%/}" == "$CACHE_ROOT" ]] || return 1
  local config=${XDG_CONFIG_HOME:-} state=${XDG_STATE_HOME:-} data=${XDG_DATA_HOME:-}
  [[ "$config" == /* ]] || config=$HOME_DIR/.config
  [[ "$state" == /* ]] || state=$HOME_DIR/.local/state
  [[ "$data" == /* ]] || data=$HOME_DIR/.local/share
  for path in "$config" "$state" "$data"; do
    path=$(realpath -m -- "$path" 2>/dev/null) || return 1
    [[ "$path" != / && "$path/" != "$CACHE_ROOT/"* && "$CACHE_ROOT/" != "$path/"* ]] || return 1
  done
}

# Bound and sum logical bytes for inspection without following links. Count
# each linked inode once within the row. An incomplete walk has no estimate.
inspect_size() {
  local kind dev ino size mtime ctime links entry bytes=0 key
  local -A seen=()
  tree_paths "$1" | stat_records | {
    while IFS= read -r -d '' kind \
      && IFS= read -r -d '' dev \
      && IFS= read -r -d '' ino \
      && IFS= read -r -d '' size \
      && IFS= read -r -d '' mtime \
      && IFS= read -r -d '' ctime \
      && IFS= read -r -d '' links \
      && IFS= read -r -d '' entry; do
      [[ "$dev" == "$HOME_DEVICE" ]] || return 1
      case "$kind" in
        'regular file'|'regular empty file'|'symbolic link') ;;
        *) continue ;;
      esac
      key=$dev:$ino
      [[ -z "${seen[$key]-}" ]] || continue
      seen["$key"]=1
      [[ "$size" =~ ^(0|[1-9][0-9]{0,14})$ ]] || return 1
      bytes=$((bytes + size))
      (( bytes <= 999999999999999 )) || return 1
    done
    printf '%s' "$bytes"
  }
}

mise_access_times_supported() {
  local mount options nearest="" nearest_options=""
  # The reviewed cache paths cannot cross a mount under HOME. Use the
  # deepest covering mount in the same snapshot used by the review boundary.
  while IFS=' ' read -r _ _ _ _ mount options _; do
    printf -v mount '%b' "$mount"
    if [[ "$CATEGORY_ROOT/" == "${mount%/}/"* ]] && (( ${#mount} > ${#nearest} )); then
      nearest=$mount
      nearest_options=$options
    fi
  done <<< "$MOUNT_SNAPSHOT"
  [[ -n "$nearest" && ",$nearest_options," != *,noatime,* ]]
}

review_cache_group() {
  local candidate=$1 type=$2 records=$3 path size atime selected=0 digest directory_modes kind owner permissions depth=
  local yay_evidence_digest="" container=$1 leaf=""
  cache_count=0 cache_excluded=null
  tree_reason=unsupported_cache_location
  cache_environment_supported || return 1
  developer_layout_supported "$type" || return 1
  if [[ "$type" == mise ]] && ! mise_access_times_supported; then
    tree_reason=mise_atime_unavailable
    return 1
  fi
  tree_reason=unsafe_cache_group
  leaf=$(cache_leaf_type "${candidate#"$CACHE_ROOT"/}")
  if [[ -n "$leaf" ]]; then
    [[ -f "$candidate" && ! -L "$candidate" ]] || return 1
    container=${candidate%/*}
  fi
  directory_modes=$(stat --printf='%F:%u:%a\n' -- "$CACHE_ROOT" "$CATEGORY_ROOT" "$container" 2>/dev/null) ||
    return 1
  while IFS=: read -r kind owner permissions; do
    [[ "$kind" == directory && "$owner" == "$EUID" && "$permissions" =~ ^[0-7]{3,4}$ ]] || return 1
    (( (8#$permissions & 022) == 0 )) || return 1
  done <<< "$directory_modes"
  if [[ ! -x /usr/bin/python3 || ! -f "$CACHE_FORMAT" || ! -r "$CACHE_FORMAT" ]]; then
    tree_reason=cache_verifier_unavailable
    return 1
  fi
  case "$type" in
    yay)
      tree_reason=yay_checkout_unverified
      yay_git_snapshot=$(yay_git_records "$container") || return 1
      depth=direct
      ;;
    mise|mesa) depth=direct ;;
  esac
  if [[ "$leaf" == yay ]]; then
    # Retention and log eligibility depend on the whole checkout, even when
    # only one previously reviewed file was explicitly selected.
    review_tree "$container" "$type" "$records" direct || return 1
  else
    review_tree "$candidate" "$type" "$records" "$depth" || return 1
  fi
  if [[ -n "$leaf" && "$leaf" != yay ]]; then
    printf '%s\0' "$container" | stat_records >> "$records" || return 1
  fi
  if ! boundary_is_current; then
    tree_reason=root_changed
    return 1
  fi
  if ! timeout -k 1 15 /usr/bin/python3 -I "$CACHE_FORMAT" "$type" "$container" \
       "$workdir" < "$records" > "$workdir/approved" 2>/dev/null; then
    tree_reason=unverifiable_tree
    if [[ "$type" == yay || "$type" == mise ]]; then tree_reason=developer_check_unavailable; fi
    return 1
  fi
  while IFS= read -r -d '' path && IFS= read -r -d '' size; do
    if [[ "${path%/*}" != "$container" ||
          ! "$size" =~ ^(0|[1-9][0-9]{0,14})$ ]]; then
      tree_reason=unverifiable_tree
      return 1
    fi
    atime=1
    if [[ "$type" == mise ]] &&
       { ! IFS= read -r -d '' atime || [[ ! "$atime" =~ ^-?[0-9]+$ ]]; }; then
      tree_reason=unverifiable_tree
      return 1
    fi
    if [[ -n "$leaf" && "$path" != "$candidate" ]]; then continue; fi
    approved["$path"]=$atime
    selected=$((selected + size))
    cache_count=$((cache_count + 1))
  done < "$workdir/approved"
  if [[ -z "$depth" ]]; then cache_excluded=$((tree_size - selected)); fi
  if (( cache_count == 0 )); then
    tree_reason=$cache_reason
    return 1
  fi
  tree_size=$selected
  if [[ "$type" == yay ]]; then
    tree_reason=yay_checkout_unverified
    [[ $(yay_git_records "$container") == "$yay_git_snapshot" ]] &&
      yay_evidence_digest=$(sha256sum < "$workdir/yay-evidence") || return 1
  fi
  if [[ -n "$leaf" ]]; then
    # Reuse the verifier-approved record, including its exact file identity.
    # Do not replace it with a new stat taken after format verification.
    if [[ "$leaf" == yay ]]; then
      cache_member_record "$candidate" "$records" > "$workdir/member" || return 1
      cat -- "$workdir/member" > "$records" || return 1
    fi
    cache_member_identity "$candidate" "$records" "$type"
    return
  fi
  digest=$(sha256sum < "$workdir/approved") &&
    tree_token=$(bind_fingerprint "$tree_token" "${digest%% *}${yay_evidence_digest%% *}$yay_git_snapshot")
}

cache_member_record() {
  local target=$1 kind dev ino size mtime ctime links path
  while IFS= read -r -d '' kind && IFS= read -r -d '' dev &&
    IFS= read -r -d '' ino && IFS= read -r -d '' size &&
    IFS= read -r -d '' mtime && IFS= read -r -d '' ctime &&
    IFS= read -r -d '' links && IFS= read -r -d '' path; do
    if [[ "$path" == "$target" ]]; then
      printf '%s\0' "$kind" "$dev" "$ino" "$size" "$mtime" "$ctime" "$links" "$path"
      return
    fi
  done < "$2"
  return 1
}

cache_member_identity() {
  local target=$1 digest
  digest=$(cache_member_record "$target" "$2" | sha256sum) || return 1
  tree_token=$(bind_fingerprint "${digest%% *}" "$3:${approved[$target]}") || return 1
  IFS= read -r -d '' tree_ino < <(cache_member_record "$target" "$2" | {
    IFS= read -r -d '' _ && IFS= read -r -d '' _ && IFS= read -r -d '' ino && printf '%s\0' "$ino"
  })
}

cache_members() {
  local group=$1 type=$2 CATEGORY_ROOT=$1
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  local kind dev ino size mtime ctime links path digest fingerprint
  capture_boundary || return 1
  [[ $(stat --printf='%F:%d:%i' -- "$group") == "${manifest_dirs[$group]-}" ]] || return 1
  while IFS= read -r -d '' kind && IFS= read -r -d '' dev &&
    IFS= read -r -d '' ino && IFS= read -r -d '' size &&
    IFS= read -r -d '' mtime && IFS= read -r -d '' ctime &&
    IFS= read -r -d '' links && IFS= read -r -d '' path; do
    [[ -n "${approved[$path]-}" && "${path%/*}" == "$group" ]] || continue
    displayable_path "$path" || return 1
    digest=$(printf '%s\0' "$kind" "$dev" "$ino" "$size" "$mtime" "$ctime" "$links" "$path" | sha256sum) ||
      return 1
    fingerprint=$(bind_fingerprint "${digest%% *}" "$type:${approved[$path]}") || return 1
    [[ -z "$ITEM_MEMBERS" ]] || ITEM_MEMBERS+=,
    ITEM_MEMBERS+="{\"path\":\"$(json_escape "$path")\",\"size\":$size,\"ino\":\"$ino\",\"tree\":\"$fingerprint\"}"
  done < "$3"
  boundary_is_current
}

scan_cache_item() {
  local path=$1
  local cache_type cache_reason cache_count cache_excluded yay_git_snapshot=""
  local tree_reason tree_size tree_ino tree_token estimate
  local -A manifest_dirs=() approved=()
  cache_policy "${path#"$CACHE_ROOT"/}"
  if [[ "${path%/*}" != "$CATEGORY_ROOT" ]]; then
    local CATEGORY_ROOT=${path%/*}
    local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
    if ! capture_boundary; then
      add_item "$path" null 0 "" blocked "$BOUNDARY_REASON" "$cache_type"
      return
    fi
    if ! boundary_is_current; then
      add_item "$path" null 0 "" blocked root_changed "$cache_type"
      return
    fi
  fi
  if [[ -n "$cache_type" ]]; then
    if review_cache_group "$path" "$cache_type" "$workdir/records"; then
      if [[ -z $(cache_leaf_type "${path#"$CACHE_ROOT"/}") ]] &&
         ! cache_members "$path" "$cache_type" "$workdir/records"; then
        ITEM_MEMBERS=""
        add_item "$path" null 0 "" blocked unverifiable_tree "$cache_type"
        return
      fi
      if boundary_is_current; then
        add_item "$path" "$tree_size" "$tree_ino" "$tree_token" eligible reviewed "$cache_type" "$cache_excluded"
      else
        ITEM_MEMBERS=""
        add_item "$path" null 0 "" blocked root_changed "$cache_type"
      fi
      ITEM_MEMBERS=""
      return
    fi
    cache_reason=$tree_reason
  fi
  if [[ "$cache_reason" == thumbnail_unverified || "$cache_reason" == fontconfig_unverified ]] &&
     [[ -n "$cache_type" && "$cache_excluded" != null ]]; then
    estimate=$cache_excluded
  else
    estimate=$(inspect_size "$path") || estimate=null
    if [[ "$estimate" == null ]]; then estimate=$(discovered_size "$path") || estimate=null; fi
  fi
  boundary_is_current || estimate=null
  add_item "$path" "$estimate" 0 "" inspect-only "$cache_reason" "$cache_type"
}

# Match parent directories inside the candidate against the verified manifest.
# Bash resolves each pathname again when it calls unlink/rmdir.
manifest_parents_are_current() {
  local path=$1 parent observed expected="" identities=()
  [[ "$path" == "$candidate" ]] && return 0
  parent=${path%/*}
  while [[ "$parent" == "$candidate" || "$parent" == "$candidate/"* ]]; do
    [[ -n "${manifest_dirs[$parent]-}" ]] || return 1
    identities+=("$parent")
    expected+="${manifest_dirs[$parent]}"$'\n'
    parent=${parent%/*}
  done
  observed=$(LC_ALL=C stat --printf='%F:%d:%i\n' -- "${identities[@]}" 2>/dev/null) &&
    [[ "$observed"$'\n' == "$expected" ]]
}

# Remove the private enumeration directory. It contains only the manifest and
# record files, so no recursive deletion is needed even for the temporary state.
cleanup_manifest_tmp() {
  local dir=$1
  rm -f -- "$dir/records" "$dir/approved" "$dir/paths" "$dir/yay-evidence" "$dir/member" 2>/dev/null
  rmdir -- "$dir" 2>/dev/null
}

make_workdir() {
  workdir=$(mktemp -d "/proc/$$/fd/$LOCK_FD/review.XXXXXXXX" 2>/dev/null) || return 1
  trap 'cleanup_manifest_tmp "$workdir"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

# Keep the single verified manifest for the children-first removal pass.
# Results are written into the caller's outcome fields, not inferred from bytes.
remove_reviewed_entry() {
  local candidate=$1
  local expected_size=$2
  local expected_fp=$3
  local metadata=$4
  local expected_ino=$5
  local records=$workdir/records entry removed=0 root_removed=0 skipped=0 mutation_failed=0 uncertain=0
  local type dev ino size mtime ctime links expected current observed rc format
  local tree_reason tree_size tree_ino tree_token evidence_reason
  local cache_count=0 cache_excluded yay_git_snapshot=""
  local -A manifest_dirs=() approved=() yay_removed_archives=()
  local review=review_tree
  if [[ "$category" == cache ]]; then
    review=review_cache_group
  fi
  if ! "$review" "$candidate" "$metadata" "$records"; then
    item_reason=$tree_reason
    return
  fi
  if [[ "$tree_token" != "$expected_fp" || "$tree_size" != "$expected_size" || "$tree_ino" != "$expected_ino" ]]; then
    item_reason=snapshot_changed
    return
  fi

  while IFS= read -r -d '' type \
    && IFS= read -r -d '' dev \
    && IFS= read -r -d '' ino \
    && IFS= read -r -d '' size \
    && IFS= read -r -d '' mtime \
    && IFS= read -r -d '' ctime \
    && IFS= read -r -d '' links \
    && IFS= read -r -d '' entry; do
    if [[ "$category" == cache && -z "${approved[$entry]-}" ]]; then
      continue
    fi
    if ! boundary_is_current; then
      item_reason=root_changed
      break
    fi
    if [[ "$category" == trash ]] &&
       { ! observed=$(sidecar_state "$candidate") || [[ "$observed" != "$metadata" ]]; }; then
      item_reason=metadata_changed
      break
    fi
    if [[ "$metadata" == yay ]]; then
      case "$entry" in
        *.pkg.tar.gz|*.pkg.tar.xz|*.pkg.tar.zst) evidence_reason=yay_retention_changed ;;
        *) evidence_reason=yay_log_eligibility_changed ;;
      esac
      if ! timeout -k 1 5 /usr/bin/python3 -I "$CACHE_FORMAT" yay-recheck \
           "${entry%/*}" "$workdir" "${entry##*/}" "${!yay_removed_archives[@]}" 2>/dev/null; then
        item_reason=$evidence_reason
        break
      fi
      if ! boundary_is_current; then
        item_reason=root_changed
        break
      fi
      if [[ $(yay_git_records "${entry%/*}") != "$yay_git_snapshot" ]]; then
        item_reason=yay_checkout_unverified
        break
      fi
    fi
    if ! manifest_parents_are_current "$entry"; then
      skipped=1
      continue
    fi

    if [[ "$type" == "directory" ]]; then
      # A directory's size, mtime, and ctime legitimately change as its
      # reviewed children are removed; its identity must not.
      format='%F\n%d\n%i'
      expected=$type$'\n'$dev$'\n'$ino
    else
      format='%F\n%d\n%i\n%s\n%y\n%z\n%h'
      expected=$type$'\n'$dev$'\n'$ino$'\n'$size$'\n'$mtime$'\n'$ctime$'\n'$links
    fi
    if ! current=$(TZ=UTC stat --printf="$format" -- "$entry" 2>/dev/null) ||
       [[ "$current" != "$expected" ]]; then
      skipped=1
      continue
    fi
    if ! mounts_unchanged; then
      item_reason=mount_boundary
      break
    fi
    if [[ "$metadata" == yay && "$evidence_reason" == yay_retention_changed &&
          ( -e "$entry.sig" || -L "$entry.sig" ) ]]; then
      item_reason=yay_checkout_unverified
      break
    fi
    if [[ "$metadata" == mise && $(stat -c '%X' -- "$entry" 2>/dev/null) != "${approved[$entry]}" ]]; then
      skipped=1
      continue
    fi
    rc=0
    if [[ "$type" == directory ]]; then
      rmdir -- "$entry" 2>/dev/null || rc=$?
    else
      unlink -- "$entry" 2>/dev/null || rc=$?
    fi
    if (( rc != 0 )); then
      if (( rc > 128 )) || ! boundary_is_current ||
         ! current=$(TZ=UTC stat --printf="$format" -- "$entry" 2>/dev/null) ||
         [[ "$current" != "$expected" ]]; then
        uncertain=1
        item_reason=entry_changed_or_removal_failed
        break
      fi
      mutation_failed=1
      continue
    fi
    if [[ "$type" != directory ]]; then
      item_bytes=$((item_bytes + size))
    fi
    if [[ "$metadata" == yay && "$evidence_reason" == yay_retention_changed ]]; then
      yay_removed_archives["${entry##*/}"]=1
    fi
    removed=$((removed + 1))
    if [[ "$entry" == "$candidate" ]]; then
      root_removed=1
    fi
  done < "$records"

  if [[ "$category" == cache ]] && (( removed == cache_count )); then
    root_removed=1
  fi
  if (( uncertain )); then
    item_status=uncertain
  elif [[ "$item_reason" == none ]] && (( ! skipped && ! mutation_failed && root_removed )); then
    item_status=removed
    return
  elif (( removed > 0 )); then
    item_status=partial
  elif (( mutation_failed )); then
    item_status=failed
  fi
  if [[ "$item_reason" == none ]]; then
    item_reason=entry_changed_or_removal_failed
  fi
}

validate_review_request() {
  local path name expected_size expected_ino expected_fp arg bytes=0
  local -A seen=()
  if (( $# % 4 != 0 )); then
    return 2
  fi

  if (( $# / 4 > MAX_REVIEWED_ITEMS )); then
    return 2
  fi
  for arg; do
    bytes=$((bytes + ${#arg} + 1))
    (( bytes <= MAX_REQUEST_BYTES )) || return 2
  done

  while (( $# >= 4 )); do
    path=$1
    expected_size=$2
    expected_ino=$3
    expected_fp=$4
    shift 4

    if [[ "$path" != "$CATEGORY_ROOT/"* || -z "${path#"$CATEGORY_ROOT"/}" ]] ||
       ! displayable_path "$path"; then
      return 2
    fi

    name=${path#"$CATEGORY_ROOT"/}
    if [[ "$name" == */* ]]; then
      [[ "$category" == cache &&
         ( "$name" =~ ^$APP_CACHE_PATHS$ || -n "$(cache_group_type "$name")" ||
           -n "$(cache_leaf_type "$name")" ) ]] || return 2
    fi
    case "$name" in
      .|..)
        return 2
        ;;
    esac
    # Validate all request fields before mutating anything. Capping each
    # estimate also keeps a full request's byte sum in Bash's integer range.
    if [[ ! "$expected_size" =~ ^(0|[1-9][0-9]{0,14})$ || ! "$expected_ino" =~ ^[1-9][0-9]{0,19}$ ||
          ! "$expected_fp" =~ ^[0-9a-f]{64}$ || -n "${seen[$path]-}" ]]; then
      return 2
    fi
    seen["$path"]=1
  done
}

remove_reviewed_sidecar() {
  local path=$1 expected=$2 observed info
  [[ "$expected" != absent ]] || return 0
  info=$TRASH_INFO/${path##*/}.trashinfo
  # A successful payload unlink/rmdir is necessary, but the name must still
  # be absent. Distinguish absence from other errors.
  if ! boundary_is_current || observed=$(LC_ALL=C stat -- "$path" 2>&1) ||
     [[ "$observed" != *': No such file or directory' ]]; then
    return 1
  fi
  if ! observed=$(sidecar_state "$path") || [[ "$observed" != "$expected" ]] ||
     ! boundary_is_current; then
    return 1
  fi
  unlink -- "$info" 2>/dev/null || return 2
}

emit_cleanup() {
  printf '{"protocol_version":1,"request_id":"%s","operation":"clean","category":"%s","status":"%s","reason_code":"%s","estimated_removed_bytes":%d,"counts":{"removed":%d,"skipped":%d,"partial":%d,"failed":%d,"uncertain":%d},"outcomes":[%s]}\n' \
    "$request_id" "$category" "$1" "$2" "${estimated:-0}" \
    "${counts[removed]}" "${counts[skipped]}" "${counts[partial]}" \
    "${counts[failed]}" "${counts[uncertain]}" "${outcomes:-}"
}

clean_cache_item() {
  local path=$1 cache_type cache_reason CATEGORY_ROOT=${1%/*}
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  if [[ "${path#"$CACHE_ROOT"/}" =~ ^$APP_CACHE_PATHS$ ]]; then
    if ! cache_environment_supported ||
       { [[ "$path" == "$CACHE_ROOT/mise/"* ]] && ! MISE_CACHE_PRUNE_AGE= developer_layout_supported mise; }; then
      item_reason=unsupported_cache_location
    elif ! capture_boundary; then
      item_reason=$BOUNDARY_REASON
    elif ! boundary_is_current; then
      item_reason=root_changed
    else
      local result
      if result=$(timeout -k 1 30 /usr/bin/python3 -I "$CACHE_FORMAT" clean-app \
           "$CACHE_ROOT" "$path" "$HOME_DEVICE" "$APP_CACHE_PATHS" "$BOUNDARY_RECORDS" "$2" "$4" "$3" 2>/dev/null); then
        IFS=' ' read -r item_status item_reason item_bytes <<< "$result"
        if [[ "$item_reason" == snapshot_changed && ( "$path" == "$CACHE_ROOT/yay/"* ||
                                                       "$path" == "$CACHE_ROOT/mise/"* ) ]]; then
          cache_policy "${path#"$CACHE_ROOT"/}"
          if [[ -n "$cache_type" ]]; then
            # Older unscoped requests may carry a legacy file fingerprint.
            item_reason=none
            remove_reviewed_entry "$path" "$2" "$3" "$cache_type" "$4"
          fi
        fi
      else
        item_status=uncertain item_reason=entry_changed_or_removal_failed
      fi
    fi
    return
  fi
  cache_policy "${path#"$CACHE_ROOT"/}"
  if [[ -z "$cache_type" ]]; then
    item_reason=$cache_reason
  elif ! capture_boundary; then
    item_reason=$BOUNDARY_REASON
  elif ! boundary_is_current; then
    item_reason=root_changed
  else
    remove_reviewed_entry "$path" "$2" "$3" "$cache_type" "$4"
  fi
}

clean_reviewed() {
  local category=$1 CATEGORY_ROOT=$2
  shift 2
  local BOUNDARY_PATHS BOUNDARY_RECORDS BOUNDARY_REASON HOME_DEVICE MOUNT_SNAPSHOT
  local path expected_size expected_ino expected_fp metadata item_reason item_status item_bytes
  local estimated=0 index=0 outcomes="" status rc root_invalid=0

  if ! validate_review_request "$@"; then
    emit_cleanup refused invalid_request
    return 2
  fi
  if ! capture_boundary; then
    if [[ "$BOUNDARY_REASON" == unsafe_root ]] && category_is_absent; then
      BOUNDARY_REASON=category_absent
    fi
    report_boundary_refusal "$BOUNDARY_REASON"
    return 1
  fi
  if ! make_workdir; then
    emit_cleanup failed scratch_unavailable
    return 1
  fi

  while (( $# >= 4 )); do
    path=$1 expected_size=$2 expected_ino=$3 expected_fp=$4
    shift 4
    item_status=skipped item_reason=none item_bytes=0
    if (( root_invalid )) || ! boundary_is_current; then
      item_reason=root_changed
    elif [[ "$category" == cache ]]; then
      clean_cache_item "$path" "$expected_size" "$expected_fp" "$expected_ino"
    elif ! metadata=$(sidecar_state "$path"); then
      item_reason=metadata_unverifiable
    else
      remove_reviewed_entry "$path" "$expected_size" "$expected_fp" "$metadata" "$expected_ino"
      if [[ "$item_status" == removed ]]; then
        rc=0
        remove_reviewed_sidecar "$path" "$metadata" || rc=$?
        if (( rc == 2 )); then
          item_status=uncertain item_reason=sidecar_removal_uncertain
        elif (( rc == 1 )); then
          item_status=partial item_reason=sidecar_retained
        fi
      fi
    fi
    if [[ "$item_reason" == root_changed || "$item_reason" == mount_boundary ]]; then
      root_invalid=1
    fi
    counts[$item_status]=$((counts[$item_status] + 1))
    estimated=$((estimated + item_bytes))
    [[ -z "$outcomes" ]] || outcomes+=,
    outcomes+="{\"index\":$index,\"status\":\"$item_status\",\"reason_code\":\"$item_reason\"}"
    index=$((index + 1))
  done

  status=skipped
  if (( counts[uncertain] )); then
    status=uncertain
  elif (( index > 0 && counts[removed] == index )); then
    status=removed
  elif (( counts[removed] || counts[partial] )); then
    status=partial
  elif (( counts[failed] )); then
    status=failed
  fi
  emit_cleanup "$status" none
}

emit_policy_cleanup() {
  printf '{"protocol_version":1,"request_id":"%s","operation":"clean","category":"%s","mode":"policy","status":"%s","reason_code":"%s","visible_before_bytes":%s,"visible_after_bytes":%s,"measured_delta_bytes":null' \
    "$request_id" "$category" "$1" "$2" "${3:-null}" "${4:-null}"
  if [[ "$category" == pacman ]]; then printf ',"retention_keep":%d' "$retention"; fi
  printf '}\n'
}

clean_policy() {
  local before=null after=null output="" rc=0 status reason
  local -a command
  if [[ ! -x /usr/bin/pkexec ]]; then
    emit_policy_cleanup refused authorization_unavailable
    return 1
  fi
  if [[ "$category" == journal ]]; then
    if [[ ! -x /usr/bin/journalctl ]]; then
      emit_policy_cleanup refused tool_unavailable
      return 1
    fi
    before=$(journal_total_bytes) || before=null
    command=(/usr/bin/journalctl --vacuum-size=50M)
  else
    if ! trusted_pacman_helper; then
      emit_policy_cleanup refused helper_unavailable
      return 1
    fi
    if [[ "$pacman_helper_state" == legacy && "$retention" != 3 ]]; then
      # The published 2.0.0 helper has a fixed three-version policy.
      emit_policy_cleanup refused helper_outdated
      return 1
    fi
    if ! output=$(bounded_output 1024 8 /usr/bin/bash -p "$PACMAN_HELPER" check-version) ||
       [[ "$output" != supported ]]; then
      emit_policy_cleanup refused unsupported_paccache
      return 1
    fi
    if [[ "$pacman_helper_state" == legacy ]]; then
      command=("$PACMAN_HELPER" prune)
    else
      command=("$PACMAN_HELPER" prune "$retention")
    fi
  fi
  output=$(bounded_interactive_output "$MAX_EXTERNAL_BYTES" 240 /usr/bin/pkexec "${command[@]}") || rc=$?
  status=uncertain reason=execution_unconfirmed
  if (( rc == 126 )); then
    status=refused reason=authorization_dismissed
  elif (( rc == 127 )); then
    status=refused reason=authorization_failed
  elif [[ "$category" == journal ]]; then
    if (( rc == 0 && ${#output} <= MAX_EXTERNAL_BYTES )); then
      status=completed reason=none
    fi
    if [[ "$status" != refused ]]; then
      after=$(journal_total_bytes) || after=null
    fi
  elif (( rc == 0 )); then
    case "$output" in
      completed) status=completed reason=none ;;
      no_candidates) status=skipped reason=no_candidates ;;
    esac
  elif (( rc == 1 )); then
    case "$output" in
      transaction_busy|transaction_lock_unavailable|unsupported_configuration|configuration_changed|inventory_changed|unsupported_paccache|preview_unverifiable|scratch_unavailable)
        status=refused reason=$output ;;
    esac
  fi
  emit_policy_cleanup "$status" "$reason" "$before" "$after"
  [[ "$status" == completed || "$status" == skipped ]]
}

if (( $# < 2 )); then
  usage
  exit 2
fi

mode=$1
category=$2
shift 2
page=0
scope=all
bulk_scan=false

case "$mode:$category" in
  scan:trash|scan:cache|scan:pacman|scan:journal|clean:trash|clean:cache|clean:pacman|clean:journal)
    request_id=""
    if [[ "${2:-}" =~ ^[a-zA-Z0-9_-]{1,48}$ ]]; then
      request_id=$2
    fi
    if [[ "$mode" == scan ]] &&
       { [[ "$category" == cache && $# == 5 && "$5" == all ]] ||
         [[ "$category" == trash && $# == 4 && "$4" == all ]]; }; then
      bulk_scan=true
      set -- "${@:1:$#-1}"
    fi
    if [[ "$mode:$category" == scan:cache ]] && (( $# == 4 )) &&
       [[ "$4" == user || "$4" == yay || "$4" == mise ]]; then
      scope=$4
      set -- "$1" "$2" "$3"
    fi
    if [[ "$mode" == scan && ( "$category" == trash || "$category" == cache ) ]] &&
       (( $# == 3 )) && [[ "$3" =~ ^(0|[1-9][0-9]{0,5})$ ]]; then
      page=$3
      set -- "$1" "$2"
    fi
    if [[ "$category" == pacman ]] && (( $# == 3 )) &&
       [[ "$3" =~ ^[1-9]$ ]] && (( $3 <= PACMAN_MAX_RETENTION )); then
      retention=$3
      set -- "$1" "$2"
    fi
    if [[ "${1:-}" != v1 || -z "$request_id" ]] ||
       { [[ "$mode" == scan || "$category" == pacman || "$category" == journal ]] && (( $# != 2 )); }; then
      report_boundary_refusal invalid_protocol
      exit 2
    fi
    shift 2
    ;;
  *)
    usage
    exit 2
    ;;
esac

lock_result=0
acquire_operation_lock || lock_result=$?
if (( lock_result != 0 )); then
  lock_reason=lock_unavailable
  if (( lock_result == 75 )); then
    lock_reason=operation_busy
  fi
  report_boundary_refusal "$lock_reason"
  exit 1
fi

case "$mode:$category" in
  scan:pacman) scan_pacman ;;
  scan:journal) scan_journal ;;
  scan:trash) scan_reviewed trash "$TRASH_FILES" ;;
  scan:cache) scan_reviewed cache "$CACHE_ROOT" ;;
  clean:pacman|clean:journal) clean_policy ;;
  clean:trash) clean_reviewed trash "$TRASH_FILES" "$@" ;;
  clean:cache) clean_reviewed cache "$CACHE_ROOT" "$@" ;;
esac
