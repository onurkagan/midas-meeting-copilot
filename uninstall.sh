#!/usr/bin/env bash
# Midas uninstaller: removes Midas and what it left on this Mac.
#
#   curl -fsSL https://raw.githubusercontent.com/onurkagan/midas-meeting-copilot/main/uninstall.sh | bash
#
#   1. Lists what it found and asks before removing anything.
#   2. Quits Midas and anything still running from its folders.
#   3. Copies your meeting logs and maps (sessions/) and your context.md and config.toml to a
#      "Midas backup <date>" folder on the Desktop (MIDAS_BACKUP=0 skips this).
#   4. Removes Midas.app, the runtime copy in ~/Library/Application Support/Midas, the source
#      folder the installer downloaded (~/midas-meeting-copilot, unless it has changes of
#      yours), the native messaging host of Midas for Chrome, the app's preferences and
#      caches, the copilot sessions versions before November 2026 left in Claude Code's
#      history, a user-wide "midas" MCP server in Claude Code, and Midas's macOS permissions.
#
# Kept: the Whisper model (~1.6 GB in ~/.cache/huggingface, which another install reuses;
# MIDAS_REMOVE_MODEL=1 removes it), and Claude Code, Python and Ollama, which other tools
# may use. Remove the Midas for Chrome extension in chrome://extensions yourself.
# Options (environment variables): MIDAS_DIR, MIDAS_HOME and MIDAS_APP_DIR, as for
# install.sh, and MIDAS_YES=1 to remove without asking.
set -euo pipefail

DIR="${MIDAS_DIR:-$HOME/midas-meeting-copilot}"
RUNTIME="${MIDAS_HOME:-$HOME/Library/Application Support/Midas}"
APP="${MIDAS_APP_DIR:-/Applications}/Midas.app"
IDS=(dev.midas.app dev.midas.overlay dev.midas.audio)
MODEL="$HOME/.cache/huggingface/hub/models--mlx-community--whisper-large-v3-turbo"
CHROME_HOST="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/dev.midas.tab.json"
# Claude Code keeps a folder's sessions under its path, with every other character as "-".
COPILOT_HISTORY="$HOME/.claude/projects/${RUNTIME//[!a-zA-Z0-9]/-}"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

if [[ -t 1 ]]; then
  bold=$'\033[1m' blue=$'\033[34m' red=$'\033[31m' reset=$'\033[0m'
else
  bold='' blue='' red='' reset=''
fi
step() { printf '\n%s→ %s%s\n' "$blue$bold" "$1" "$reset"; }
fail() { printf '\n%sError:%s %s\n' "$red$bold" "$reset" "$1" >&2; exit 1; }
has_tty() { (exec </dev/tty) 2>/dev/null; }

# Every folder this script deletes comes from a variable: never let one be / or the home folder.
for path in "$DIR" "$RUNTIME" "$APP"; do
  case "$path" in
    / | "$HOME" | "$HOME/" | "" | [!/]*) fail "Refusing to remove '$path'. Check MIDAS_DIR, MIDAS_HOME and MIDAS_APP_DIR." ;;
  esac
done

is_app() { [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)" == dev.midas.app ]]; }
is_source() { [[ -x "$1/midas" && -f "$1/install.sh" ]]; }
source_changed() { [[ -d "$DIR/.git" && -n "$(git -C "$DIR" status --porcelain 2>/dev/null)" ]]; }

# Preferences, caches and web data macOS keeps for the app and the panel.
library_items() {
  local id folder path
  for id in "${IDS[@]}"; do
    [[ -e "$HOME/Library/Preferences/$id.plist" ]] && echo "$HOME/Library/Preferences/$id.plist"
    for folder in Caches WebKit HTTPStorages "Saved Application State"; do
      for path in "$HOME/Library/$folder/$id" "$HOME/Library/$folder/$id.savedState"; do
        [[ -e "$path" ]] && echo "$path"
      done
    done
  done
  return 0
}

found=()
find_midas() {
  is_app && found+=("$APP")
  [[ -d "$RUNTIME" ]] && found+=("$RUNTIME")
  if is_source "$DIR"; then
    source_changed || found+=("$DIR")
  fi
  [[ -e "$CHROME_HOST" ]] && found+=("$CHROME_HOST")
  [[ -d "$COPILOT_HISTORY" ]] && found+=("$COPILOT_HISTORY")
  local item
  while IFS= read -r item; do found+=("$item"); done < <(library_items)
  if [[ "${MIDAS_REMOVE_MODEL:-0}" == 1 && -d "$MODEL" ]]; then found+=("$MODEL"); fi
  return 0
}

confirm() {
  printf '%sMidas%s: these will be removed from this Mac:\n\n' "$bold" "$reset"
  printf '  %s\n' "${found[@]}"
  [[ "${MIDAS_YES:-0}" == 1 ]] && return
  has_tty || fail "Run this in Terminal to answer the question, or set MIDAS_YES=1."
  printf '\nYour meeting logs are copied to the Desktop first. Remove Midas? [y/N] '
  local answer
  read -r answer </dev/tty || answer=""
  [[ "$answer" == [yY]* ]] || { echo "Nothing was removed."; exit 0; }
}

# Ends the processes whose command line contains $1, except this script.
stop_matching() {
  local pid
  for pid in $(pgrep -f -- "$1" || true); do
    [[ "$pid" == "$$" || "$pid" == "$PPID" ]] || kill "$pid" 2>/dev/null || true
  done
}

quit_midas() {
  step "Quitting Midas"
  if pgrep -f -- "$APP/Contents/MacOS/Midas" >/dev/null; then
    osascript -e 'tell application id "dev.midas.app" to quit' >/dev/null 2>&1 || true
    local waited=0
    while pgrep -f -- "$APP/Contents/MacOS/Midas" >/dev/null && ((waited < 10)); do sleep 1; waited=$((waited + 1)); done
  fi
  # The daemon, midas-audio, the copilot and Midas for Chrome's host run from these folders.
  stop_matching "$APP/Contents/MacOS/"
  stop_matching "$RUNTIME/"
  is_source "$DIR" && stop_matching "$DIR/"
  sleep 1
}

backup=""
back_up() {
  [[ "${MIDAS_BACKUP:-1}" == 0 ]] && return
  local desktop="$HOME/Desktop" folder name kept saved=0
  [[ -d "$desktop" ]] || desktop="$HOME"
  local dest
  dest="$desktop/Midas backup $(date '+%Y-%m-%d %H.%M')"
  # Only from the folders about to be removed.
  for folder in "${found[@]}"; do
    [[ "$folder" == "$RUNTIME" || "$folder" == "$DIR" ]] || continue
    name="${folder##*/}"
    kept=0
    if [[ -d "$folder/sessions" && -n "$(ls -A "$folder/sessions")" ]]; then
      mkdir -p "$dest/$name"
      cp -R "$folder/sessions" "$dest/$name/"
      kept=1
    fi
    if [[ -f "$folder/context.md" ]] && ! cmp -s "$folder/context.md" "$folder/context.example.md"; then
      mkdir -p "$dest/$name"
      cp "$folder/context.md" "$dest/$name/"
      kept=1
    fi
    if ((kept)); then
      [[ -f "$folder/config.toml" ]] && cp "$folder/config.toml" "$dest/$name/"
      saved=1
    fi
  done
  if ((saved)); then
    step "Copied your meeting logs and notes to $dest"
    backup="$dest"
  fi
}

remove() {
  step "Removing Midas"
  local id
  for id in "${IDS[@]}"; do defaults delete "$id" >/dev/null 2>&1 || true; done
  local item
  for item in "${found[@]}"; do rm -rf "${item:?}"; done
  if command -v claude >/dev/null && claude mcp get midas </dev/null >/dev/null 2>&1; then
    claude mcp remove midas -s user </dev/null >/dev/null 2>&1 || true
  fi
  # Allowed again when Midas asks after another install.
  for id in "${IDS[@]}"; do tccutil reset All "$id" >/dev/null 2>&1 || true; done
}

finish() {
  printf '\n%sMidas is removed.%s\n\n' "$bold" "$reset"
  [[ -z "$backup" ]] || echo "  • Your meeting logs and notes: $backup"
  if is_source "$DIR" && source_changed; then
    echo "  • $DIR has changes of yours, so it was kept. Delete it yourself when you no longer need it."
  fi
  local here
  if [[ -f "${BASH_SOURCE[0]:-}" ]]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ "$here" != "$DIR" ]] && is_source "$here"; then
      echo "  • This copy of Midas, $here, was kept. Delete it yourself when you no longer need it."
    fi
  fi
  [[ -d "$MODEL" ]] && echo "  • The Whisper model was kept for another install: $MODEL"
  echo "  • If you added Midas for Chrome, remove it in chrome://extensions."
  echo "  • To install Midas again: curl -fsSL https://raw.githubusercontent.com/onurkagan/midas-meeting-copilot/main/install.sh | bash"
}

main() {
  find_midas
  if ((${#found[@]} == 0)); then
    echo "Midas isn't installed on this Mac: nothing to remove."
    exit 0
  fi
  confirm
  quit_midas
  back_up
  remove
  finish
}

# Everything runs from here, so a download cut short by the network can't run half a script.
main "$@"
