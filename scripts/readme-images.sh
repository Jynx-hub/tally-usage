#!/bin/bash
# Redraw docs/hero-light.png and docs/hero-dark.png. Run scripts/build.sh first; needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
build/Tally.app/Contents/MacOS/Tally --render-previews build/previews --sample
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
for theme in light dark; do
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$profile" \
    --no-first-run --no-default-browser-check --allow-file-access-from-files --hide-scrollbars \
    --force-device-scale-factor=2 --window-size=1000,625 --default-background-color=00000000 --virtual-time-budget=2000 \
    --screenshot="$PWD/docs/hero-$theme.png" "file://$PWD/docs/hero.html?$theme" 2>/dev/null
  echo "docs/hero-$theme.png"
done
