#!/bin/bash
# Quits Lagrange, builds it, and opens it again.
#   scripts/run.sh              open it as usual
#   scripts/run.sh --first-run  show what a new user sees (your pairing is kept)
set -euo pipefail
cd "$(dirname "$0")/.."

osascript -e 'if application id "app.lagrange.menubar" is running then quit app id "app.lagrange.menubar"'
for _ in $(seq 20); do
    pgrep -x Lagrange >/dev/null || break
    sleep 0.5
done
if pgrep -x Lagrange >/dev/null; then
    echo "Lagrange did not quit. Quit it from the menu bar, then try again." >&2
    exit 1
fi
[ -d build ] || cmake -S . -B build
cmake --build build -j8
open build/Lagrange.app --args "$@"
