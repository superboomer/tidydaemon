#!/bin/zsh

# Conservative, unattended cleanup for macOS user caches.
# This script intentionally never touches Documents, Downloads, Trash,
# application data, or system-wide directories.

emulate -L zsh
setopt NO_UNSET PIPE_FAIL

readonly PROGRAM_NAME="tidy-daemon"
readonly DEFAULT_CACHE_DAYS=14
readonly DEFAULT_LOG_DAYS=30
readonly MAX_LOG_BYTES=5242880

dry_run=0
verbose=0
deep=0
cache_days=$DEFAULT_CACHE_DAYS
log_days=$DEFAULT_LOG_DAYS
log_file="${TIDY_DAEMON_LOG:-$HOME/Library/Logs/tidy-daemon.log}"
lock_dir="${TMPDIR:-/tmp}/tidy-daemon-${UID}.lock"

usage() {
  cat <<'EOF'
Usage: tidy-daemon.zsh [options]

Options:
  --dry-run          Show what would be removed without changing anything.
  --deep             Also clean developer caches, Homebrew, and stopped Podman containers.
  --cache-days N     Remove cache files older than N days (default: 14).
  --log-days N       Remove log files older than N days (default: 30).
  --verbose          Write each matching path to the log.
  -h, --help         Show this help.
EOF
}

is_non_negative_integer() {
  [[ "$1" == <-> ]]
}

while (( $# > 0 )); do
  case "$1" in
    --dry-run)
      dry_run=1
      ;;
    --deep)
      deep=1
      ;;
    --verbose)
      verbose=1
      ;;
    --cache-days|--log-days)
      option="$1"
      shift
      if (( $# == 0 )) || ! is_non_negative_integer "$1"; then
        print -u2 -- "${PROGRAM_NAME}: ${option} requires a non-negative integer"
        exit 2
      fi
      if [[ "$option" == "--cache-days" ]]; then
        cache_days="$1"
      else
        log_days="$1"
      fi
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      print -u2 -- "${PROGRAM_NAME}: unknown option: $1"
      usage >&2
      exit 2
      ;;
  esac
  shift
done

mkdir -p -- "${log_file:h}"

# Keep unattended logs bounded.
if [[ -f "$log_file" ]]; then
  log_size=$(stat -f '%z' "$log_file" 2>/dev/null || print 0)
  if (( log_size > MAX_LOG_BYTES )); then
    mv -f -- "$log_file" "${log_file}.old"
  fi
fi

log() {
  local line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  print -r -- "$line" >> "$log_file"
  print -r -- "$line"
}

if ! mkdir -- "$lock_dir" 2>/dev/null; then
  log "Another cleanup is already running; exiting."
  exit 0
fi

manifest=$(mktemp "${TMPDIR:-/tmp}/tidy-daemon.XXXXXX") || {
  rmdir -- "$lock_dir" 2>/dev/null
  exit 1
}

cleanup_runtime_files() {
  rm -f -- "$manifest"
  rmdir -- "$lock_dir" 2>/dev/null
}
trap cleanup_runtime_files EXIT HUP INT TERM

typeset -i total_files=0
typeset -i total_bytes=0
typeset -i failures=0

clean_target() {
  local target="$1"
  local days="$2"
  local label="$3"
  local item_path size
  typeset -i matched=0
  typeset -i bytes=0

  [[ -d "$target" ]] || return 0

  # Refuse paths outside the current user's home even if this file is edited.
  case "$target" in
    "$HOME"/*) ;;
    *)
      log "SKIP unsafe target: $target"
      (( failures++ ))
      return 0
      ;;
  esac

  : > "$manifest"
  if ! find "$target" -mindepth 1 \( -type f -o -type l \) -mtime "+${days}" -print0 > "$manifest" 2>/dev/null; then
    log "WARN some paths in $label could not be inspected (macOS privacy permissions may be the reason)."
  fi

  while IFS= read -r -d $'\0' item_path; do
    (( matched++ ))
    (( verbose )) && log "MATCH $item_path"
  done < "$manifest"

  # xargs batches stat/rm calls. This matters for cache trees containing tens
  # of thousands of files and remains safe for whitespace and newlines.
  if (( matched > 0 )); then
    size=$(xargs -0 stat -f '%z' < "$manifest" 2>/dev/null |
      awk '{ total += $1 } END { printf "%.0f", total + 0 }')
    [[ "$size" == <-> ]] && bytes="$size"
  fi

  if (( ! dry_run && matched > 0 )); then
    if ! xargs -0 rm -f -- < "$manifest" 2>/dev/null; then
      (( failures++ ))
      log "WARN one or more files in $label could not be removed."
    fi

    # Remove only directories left empty by the file cleanup; keep target itself.
    find "$target" -depth -mindepth 1 -type d -empty -delete 2>/dev/null || true
  fi

  (( total_files += matched ))
  (( total_bytes += bytes ))
  log "${label}: ${matched} files, approximately $(format_bytes "$bytes")$([[ $dry_run == 1 ]] && print ' eligible' || print ' processed')."
}

format_bytes() {
  local bytes="$1"
  if (( bytes >= 1073741824 )); then
    printf '%.2f GB' "$(( bytes / 1073741824.0 ))"
  elif (( bytes >= 1048576 )); then
    printf '%.1f MB' "$(( bytes / 1048576.0 ))"
  elif (( bytes >= 1024 )); then
    printf '%.1f KB' "$(( bytes / 1024.0 ))"
  else
    printf '%d B' "$bytes"
  fi
}

clean_homebrew() {
  local output command_status action line

  if (( ! ${+commands[brew]} )); then
    log "Homebrew: not installed; skipping."
    return 0
  fi

  if (( dry_run )); then
    action="preview"
    output=$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_AUTOREMOVE=1 \
      brew cleanup --dry-run "--prune=${cache_days}" 2>&1)
  else
    action="cleanup"
    output=$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_AUTOREMOVE=1 \
      brew cleanup "--prune=${cache_days}" 2>&1)
  fi
  command_status=$?

  if (( verbose )) && [[ -n "$output" ]]; then
    while IFS= read -r line; do
      log "Homebrew: $line"
    done <<< "$output"
  fi

  if (( command_status == 0 )); then
    log "Homebrew: ${action} completed (automatic formula removal disabled)."
  else
    (( failures++ ))
    log "WARN Homebrew ${action} failed; rerun with --verbose for details."
  fi
}

prune_podman_containers() {
  local listing line state output
  typeset -i eligible=0
  typeset -i removed=0

  if (( ! ${+commands[podman]} )); then
    log "Podman: not installed; skipping."
    return 0
  fi

  # On macOS Podman normally uses a VM. Do not start it from an unattended
  # cleanup job; prune whenever it is already available.
  if ! listing=$(podman ps --all --format '{{.ID}}|{{.Names}}|{{.State}}' 2>/dev/null); then
    log "Podman: unavailable (the machine may be stopped); skipping."
    return 0
  fi

  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    state="${line##*|}"
    case "$state" in
      running|paused) ;;
      *)
        (( eligible++ ))
        (( verbose )) && log "Podman MATCH ${line}"
        ;;
    esac
  done <<< "$listing"

  if (( dry_run )); then
    log "Podman: ${eligible} non-running container(s) eligible; images and volumes are excluded."
    return 0
  fi

  if (( eligible == 0 )); then
    log "Podman: no non-running containers to remove."
    return 0
  fi

  if output=$(podman container prune --force 2>&1); then
    if [[ -n "$output" ]]; then
      removed=$(print -r -- "$output" | awk 'NF { count++ } END { print count + 0 }')
      (( verbose )) && log "Podman removed IDs: ${output//$'\n'/, }"
    fi
    log "Podman: removed ${removed} non-running container(s); images and volumes were kept."
  else
    (( failures++ ))
    log "WARN Podman container cleanup failed$([[ -n "$output" ]] && print ": $output")."
  fi
}

if (( dry_run )); then
  log "Starting dry run (nothing will be removed)."
else
  log "Starting cleanup."
fi

clean_target "$HOME/Library/Caches" "$cache_days" "User caches"
clean_target "$HOME/.cache" "$cache_days" "Command-line caches"
clean_target "$HOME/.npm/_cacache" "$cache_days" "npm cache"
clean_target "$HOME/Library/Developer/Xcode/DerivedData" "$cache_days" "Xcode DerivedData"
clean_target "$HOME/Library/Logs" "$log_days" "Old user logs"

if (( deep )); then
  log "Deep cleanup enabled."
  clean_target "$HOME/.gradle/caches" "$cache_days" "Gradle caches"
  clean_target "$HOME/.pub-cache" "$cache_days" "Dart and Flutter Pub cache"
  clean_homebrew
  prune_podman_containers
fi

log "Finished: ${total_files} files, approximately $(format_bytes "$total_bytes"); warnings: ${failures}."
exit $(( failures > 0 ? 1 : 0 ))
