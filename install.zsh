#!/bin/zsh

emulate -L zsh
setopt ERR_EXIT NO_UNSET PIPE_FAIL

readonly LABEL="dev.tidy-daemon.agent"
readonly APP_DIR="$HOME/Library/Application Support/tidy-daemon"
readonly SCRIPT_PATH="$APP_DIR/tidy-daemon.zsh"
readonly PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
readonly LEGACY_LABEL="dev.macos-clean.agent"
readonly LEGACY_APP_DIR="$HOME/Library/Application Support/macos-clean"
readonly LEGACY_PLIST_PATH="$HOME/Library/LaunchAgents/${LEGACY_LABEL}.plist"

interval_days="${1:-3}"
if [[ "$interval_days" != <-> ]] || (( interval_days < 1 || interval_days > 30 )); then
  print -u2 -- "Usage: ./install.zsh [interval-days]  # 1 through 30, default: 3"
  exit 2
fi

script_dir="${0:A:h}"
if [[ ! -f "$script_dir/tidy-daemon.zsh" ]]; then
  print -u2 -- "tidy-daemon.zsh was not found next to the installer."
  exit 1
fi

mkdir -p -- "$APP_DIR" "${PLIST_PATH:h}" "$HOME/Library/Logs"
install -m 755 -- "$script_dir/tidy-daemon.zsh" "$SCRIPT_PATH"

interval_seconds=$(( interval_days * 24 * 60 * 60 ))
escaped_script=${SCRIPT_PATH//&/&amp;}
escaped_script=${escaped_script//</&lt;}
escaped_script=${escaped_script//>/&gt;}
escaped_log=${HOME//&/&amp;}
escaped_log=${escaped_log//</&lt;}
escaped_log=${escaped_log//>/&gt;}

plist_contents="<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string>
    <string>${escaped_script}</string>
    <string>--deep</string>
  </array>
  <key>StartInterval</key>
  <integer>${interval_seconds}</integer>
  <key>RunAtLoad</key>
  <false/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>LowPriorityIO</key>
  <true/>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StandardOutPath</key>
  <string>${escaped_log}/Library/Logs/tidy-daemon.launchd.log</string>
  <key>StandardErrorPath</key>
  <string>${escaped_log}/Library/Logs/tidy-daemon.launchd.log</string>
</dict>
</plist>"

print -r -- "$plist_contents" > "$PLIST_PATH"
plutil -lint "$PLIST_PATH" >/dev/null

# Remove the previous macos-clean installation during an in-place rename.
launchctl bootout "gui/${UID}" "$LEGACY_PLIST_PATH" 2>/dev/null || true
[[ -f "$LEGACY_PLIST_PATH" ]] && rm -f -- "$LEGACY_PLIST_PATH"
[[ -f "$LEGACY_APP_DIR/macos-clean.zsh" ]] && rm -f -- "$LEGACY_APP_DIR/macos-clean.zsh"
[[ -d "$LEGACY_APP_DIR" ]] && rmdir -- "$LEGACY_APP_DIR" 2>/dev/null || true

# Reload an existing agent, if present. A missing old job is normal.
launchctl bootout "gui/${UID}" "$PLIST_PATH" 2>/dev/null || true
launchctl bootstrap "gui/${UID}" "$PLIST_PATH"

print -- "Installed. Deep cleanup will run every ${interval_days} day(s)."
print -- "Preview now:  $SCRIPT_PATH --deep --dry-run"
print -- "Run now:      launchctl kickstart gui/${UID}/${LABEL}"
print -- "Main log:     $HOME/Library/Logs/tidy-daemon.log"
