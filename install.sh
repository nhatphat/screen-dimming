#!/usr/bin/env bash
# ScreenDimmer installer / updater.
#   curl -fsSL https://raw.githubusercontent.com/nhatphat/screen-dimming/main/install.sh | bash
# Run the same command again to update.
set -euo pipefail

REPO_URL="${SCREENDIMMER_REPO:-https://github.com/nhatphat/screen-dimming.git}"
BRANCH="${SCREENDIMMER_BRANCH:-main}"
SRC_DIR="${SCREENDIMMER_SRC:-$HOME/Library/Application Support/ScreenDimmer/src}"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || fail "ScreenDimmer only runs on macOS."

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MACOS_MAJOR >= 13 )) || fail "macOS 13 Ventura or later is required (you have $(sw_vers -productVersion))."

# Command Line Tools provide both git and swiftc.
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  say "Xcode Command Line Tools are required. Opening the installer…"
  xcode-select --install >/dev/null 2>&1 || true
  fail "Finish installing the Command Line Tools, then run this command again."
fi

if [[ -d "$SRC_DIR/.git" ]]; then
  say "Updating source in $SRC_DIR"
  git -C "$SRC_DIR" fetch --quiet --depth 1 origin "$BRANCH"
  git -C "$SRC_DIR" reset --quiet --hard FETCH_HEAD
else
  say "Downloading source to $SRC_DIR"
  rm -rf "$SRC_DIR"
  mkdir -p "$(dirname "$SRC_DIR")"
  git clone --quiet --depth 1 --branch "$BRANCH" "$REPO_URL" "$SRC_DIR"
fi

say "Building (version $(git -C "$SRC_DIR" rev-parse --short HEAD))"
bash "$SRC_DIR/build.sh" </dev/null

say "Done. ScreenDimmer is in ~/Applications and running (moon icon in the menu bar)."
