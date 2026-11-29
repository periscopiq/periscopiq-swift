#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# Baseline: explicit argument, else the latest release tag, else the pre-release commit.
baseline="${1:-$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || git rev-list --max-parents=0 HEAD | tail -1)}"
echo "API baseline: $baseline"
if ! git rev-parse --verify "${baseline}^{commit}" >/dev/null 2>&1; then
    echo "API baseline '$baseline' is not available in this checkout." >&2
    exit 1
fi
if [[ ! -f VERSION ]]; then
    echo "VERSION file is required for API stability checks." >&2
    exit 1
fi

current_version="$(tr -d '[:space:]' < VERSION)"
if [[ ! "$current_version" =~ ^([0-9]+)\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]]; then
    echo "VERSION must contain a semantic version (MAJOR.MINOR.PATCH)." >&2
    exit 1
fi
current_major="${BASH_REMATCH[1]}"

sdk_version="$(sed -n 's/.*name: "@periscopiq\/swift", version: "\([^"]*\)".*/\1/p' Sources/PeriscopIQ/WireEncoding.swift)"
if [[ "$sdk_version" != "$current_version" ]]; then
    echo "VERSION ($current_version) must equal the SDK version in WireEncoding.swift ($sdk_version)." >&2
    exit 1
fi

baseline_version="$(git show "${baseline}:VERSION" 2>/dev/null | tr -d '[:space:]' || true)"
if [[ -z "$baseline_version" ]]; then
    baseline_version="0.1.0"
fi
if [[ ! "$baseline_version" =~ ^([0-9]+)\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]]; then
    echo "Baseline VERSION '$baseline_version' is not semantic." >&2
    exit 1
fi
baseline_major="${BASH_REMATCH[1]}"

set +e
output="$(swift package diagnose-api-breaking-changes "$baseline" --products PeriscopIQ 2>&1)"
status=$?
set -e
printf '%s\n' "$output"

if [[ "$output" == *"API breakage:"* ]]; then
    if [[ "$current_major" == "$baseline_major" ]]; then
        echo "Breaking public API change requires incrementing VERSION's major number." >&2
        exit 1
    fi
    echo "Breaking API change accepted for major version $current_major."
elif [[ "$status" -ne 0 ]]; then
    echo "SwiftPM API comparison failed for reasons other than an API breakage." >&2
    exit "$status"
fi
