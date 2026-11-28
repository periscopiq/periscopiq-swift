#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/periscopiq-build.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

start="$(date +%s)"
swift build --scratch-path "$scratch" -c release --product PeriscopIQ
elapsed="$(($(date +%s) - start))"
bin_path="$(swift build --show-bin-path --scratch-path "$scratch" -c release)"
if stat -f%z /dev/null >/dev/null 2>&1; then size_flag=(-f%z); else size_flag=(-c%s); fi
artifact_bytes="$(find "$bin_path" -type f \( -name '*.o' -o -name '*.swiftmodule' \) -print0 | xargs -0 stat "${size_flag[@]}" | awk '{ s += $1 } END { print s + 0 }')"
if [[ -z "$artifact_bytes" || "$artifact_bytes" -eq 0 ]]; then
    echo "No compiled object or Swift module artifacts were measured." >&2
    exit 1
fi

printf 'Release build: %s seconds (limit 120)\n' "$elapsed"
printf 'Compiled object and module artifacts: %s bytes (limit 8388608)\n' "$artifact_bytes"
if (( elapsed > 120 )); then
    echo "Release build exceeded the documented time limit." >&2
    exit 1
fi
if (( artifact_bytes > 8 * 1024 * 1024 )); then
    echo "Compiled artifacts exceeded the documented size limit." >&2
    exit 1
fi
