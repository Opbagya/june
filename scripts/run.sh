#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh

# Keep the bundle at a stable path: macOS privacy grants are tied to it.
# JUNE_LATENCY=1 prints per-stage timings in the HUD and Console.
pkill -x JUNE 2>/dev/null || true
sleep 0.2
JUNE_LATENCY="${JUNE_LATENCY:-1}" \
JUNE_ENDPOINT="${JUNE_ENDPOINT:-0.7}" \
JUNE_LOCALE="${JUNE_LOCALE:-en-GB}" \
  "build/JUNE.app/Contents/MacOS/JUNE" >"${TMPDIR:-/tmp}/june.log" 2>&1 &

echo "JUNE running (log: ${TMPDIR:-/tmp}/june.log)"
