#!/bin/zsh

emulate -L zsh
setopt NO_UNSET

readonly LABEL="dev.tidy-daemon.agent"
readonly APP_DIR="$HOME/Library/Application Support/tidy-daemon"
readonly PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
readonly LEGACY_LABEL="dev.macos-clean.agent"
readonly LEGACY_APP_DIR="$HOME/Library/Application Support/macos-clean"
readonly LEGACY_PLIST_PATH="$HOME/Library/LaunchAgents/${LEGACY_LABEL}.plist"

launchctl bootout "gui/${UID}" "$PLIST_PATH" 2>/dev/null || true
launchctl bootout "gui/${UID}" "$LEGACY_PLIST_PATH" 2>/dev/null || true

# These paths are deliberately explicit. Logs are retained for inspection.
if [[ -f "$PLIST_PATH" ]]; then
  rm -f -- "$PLIST_PATH"
fi
if [[ -f "$APP_DIR/tidy-daemon.zsh" ]]; then
  rm -f -- "$APP_DIR/tidy-daemon.zsh"
fi
if [[ -d "$APP_DIR" ]]; then
  rmdir -- "$APP_DIR" 2>/dev/null || true
fi

if [[ -f "$LEGACY_PLIST_PATH" ]]; then
  rm -f -- "$LEGACY_PLIST_PATH"
fi
if [[ -f "$LEGACY_APP_DIR/macos-clean.zsh" ]]; then
  rm -f -- "$LEGACY_APP_DIR/macos-clean.zsh"
fi
if [[ -d "$LEGACY_APP_DIR" ]]; then
  rmdir -- "$LEGACY_APP_DIR" 2>/dev/null || true
fi

print -- "TidyDaemon has been disabled and uninstalled. Logs were kept in ~/Library/Logs."
