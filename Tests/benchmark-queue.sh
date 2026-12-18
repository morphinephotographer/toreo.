#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 6 -O Sources/{SafariHandoff,WebTransferEngine,WebDownloads,Localization}.swift Tests/QueueBenchmark.swift -o "$tmp/benchmark"
echo "jobs,run,pause_ms"
"$tmp/benchmark"
