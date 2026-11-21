#!/usr/bin/env bash
# Run the installed bundle's non-interactive suite under a bounded watchdog.
set -eu
BUNDLE_DIR="${1:?Supply the path to Cippenheimer.app}"
echo "==> Running end-to-end test suite (20s watchdog)"
set +e
"$BUNDLE_DIR/Contents/MacOS/Cippenheimer" --e2e-test &
APP_PID=$!

(
    sleep 20
    if kill -0 "$APP_PID" 2>/dev/null; then
        echo "error: E2E test timed out after 20 seconds" >&2
        kill -9 "$APP_PID" 2>/dev/null
    fi
) &
WATCHDOG_PID=$!

wait "$APP_PID"
STATUS=$?

kill "$WATCHDOG_PID" 2>/dev/null || true
wait "$WATCHDOG_PID" 2>/dev/null || true

echo "==> E2E exit status: $STATUS"
exit "$STATUS"
