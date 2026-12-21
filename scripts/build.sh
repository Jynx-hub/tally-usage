#!/bin/bash
# Build Tally from source. Needs Xcode 16 or later and XcodeGen; no Apple developer account.
#   scripts/build.sh              build into build/Tally.app
#   scripts/build.sh --install    also copy it to /Applications and open it
#   scripts/build.sh --zip        also make build/Tally.zip and its checksum
# Environment:
#   TALLY_VERSION          version to stamp, e.g. 1.2.0 (default: the one in project.yml)
#   TALLY_SIGN_IDENTITY    a codesign identity to use instead of ad hoc signing
set -euo pipefail

cd "$(dirname "$0")/.."
install=0 zip=0
for arg in "$@"; do
  case "$arg" in
    --install) install=1 ;;
    --zip) zip=1 ;;
    *) sed -n '2,8p' "$0"; exit 2 ;;
  esac
done

command -v xcodegen >/dev/null || { echo "XcodeGen is missing. Install it with: brew install xcodegen" >&2; exit 1; }
xcodebuild -version >/dev/null 2>&1 || {
  echo "Tally needs the full Xcode app, not just the command line tools." >&2
  echo "Install it from the App Store, then run: sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
}

settings=(CODE_SIGN_IDENTITY="${TALLY_SIGN_IDENTITY:--}")
if [ -n "${TALLY_VERSION:-}" ]; then settings+=(MARKETING_VERSION="$TALLY_VERSION"); fi

xcodegen generate --quiet
xcodebuild -project Tally.xcodeproj -scheme Tally -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build/dd -quiet build "${settings[@]}"

app="build/Tally.app"
rm -rf "$app"
ditto build/dd/Build/Products/Release/Tally.app "$app"
codesign --verify --strict --deep "$app"
echo "built $app"

if [ "$zip" = 1 ]; then
  rm -f build/Tally.zip build/Tally.zip.sha256
  ditto -c -k --keepParent "$app" build/Tally.zip
  (cd build && shasum -a 256 Tally.zip > Tally.zip.sha256)
  echo "built build/Tally.zip"
fi

if [ "$install" = 1 ]; then
  dest="/Applications/Tally.app"
  if [ -e "$dest" ]; then
    id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$dest/Contents/Info.plist" 2>/dev/null || true)
    if [ "$id" != "io.github.jynx-hub.tally" ]; then
      echo "$dest is a different app (${id:-unknown}), so it was left alone." >&2
      echo "Move it first, or copy build/Tally.app somewhere else yourself." >&2
      exit 1
    fi
  fi
  # Quit the installed copy first: only a process whose executable is exactly that one.
  for pid in $(pgrep -x Tally || true); do
    if [ "$(ps -o comm= -p "$pid")" = "$dest/Contents/MacOS/Tally" ]; then kill "$pid"; fi
  done
  rm -rf "$dest"
  ditto "$app" "$dest"
  open -g "$dest"
  echo "installed $dest and opened it (look in the menu bar)"
fi
