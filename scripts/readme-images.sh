#!/bin/bash
# Redraw docs/hero-light.png, docs/hero-dark.png and the link preview, docs/site/og.png. Run scripts/build.sh first; needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")/.."
build/Tally.app/Contents/MacOS/Tally --render-previews build/previews --sample
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
shot() { # page, picture, scale, size
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$profile" \
    --no-first-run --no-default-browser-check --allow-file-access-from-files --hide-scrollbars \
    --force-device-scale-factor="$3" --window-size="$4" --default-background-color=00000000 --virtual-time-budget=2000 \
    --screenshot="$PWD/docs/$2" "file://$PWD/docs/$1" 2>/dev/null
  echo "docs/$2"
}
for theme in light dark; do shot "hero.html?$theme" "hero-$theme.png" 2 1000,625; done
shot og.html site/og.png 1 1200,630
