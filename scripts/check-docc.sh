#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
if ! command -v xcrun >/dev/null 2>&1; then
    echo "DocC check requires xcrun on the Apple build machine." >&2
    exit 1
fi

output="$(mktemp -d "${TMPDIR:-/tmp}/periscopiq-docc.XXXXXX")"
trap 'rm -rf "$output"' EXIT
swift package --scratch-path "$output/build" dump-symbol-graph --minimum-access-level public
symbol_graphs="$output/build/out/symbolgraph"
if [[ ! -d "$symbol_graphs" ]]; then
    echo "SwiftPM did not produce the public symbol graph." >&2
    exit 1
fi
xcrun docc convert Sources/PeriscopIQ/PeriscopIQ.docc \
    --additional-symbol-graph-dir "$symbol_graphs" \
    --fallback-display-name PeriscopIQ \
    --fallback-bundle-identifier com.periscopiq.swift \
    --output-path "$output/PeriscopIQ.doccarchive" \
    --warnings-as-errors
