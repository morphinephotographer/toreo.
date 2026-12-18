#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
server=""
cleanup() { if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi; rm -rf "$tmp"; }
trap cleanup EXIT
python3 Tests/range_server.py >"$tmp/port" 2>"$tmp/http.log" &
server=$!
for _ in {1..50}; do [[ ! -s "$tmp/port" ]] || break; sleep .1; done
xcrun swiftc -swift-version 6 -O Sources/SafariHandoff.swift Sources/WebTransferEngine.swift Sources/WebDownloads.swift Sources/Localization.swift Tests/RecoveryChecks.swift Tests/WebTransferChecks.swift -o "$tmp/check"
"$tmp/check" "http://127.0.0.1:$(cat "$tmp/port")"
for f in Safari/Extension/*.js; do node --check "$f"; done
node Tests/safari-click-check.cjs
node Tests/safari-popup-check.cjs
node Tests/safari-background-check.cjs
xcrun swiftc -swift-version 6 Sources/FinderActions.swift Sources/Localization.swift Tests/FinderChecks.swift -o "$tmp/finder"
"$tmp/finder"
