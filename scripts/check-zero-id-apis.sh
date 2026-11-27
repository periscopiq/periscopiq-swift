#!/usr/bin/env bash
# Zero-ID mode source check (issue #116).
#
# Fails when forbidden APIs appear in Sources/:
#   never allowed:    UserDefaults, FileManager, Keychain/SecItem,
#                     identifierForVendor, advertisingIdentifier,
#                     ASIdentifierManager
#   allow-listed only: required-reason APIs (systemUptime, mach_absolute_time,
#                     creationDate, modificationDate, volumeAvailableCapacity,
#                     activeKeyboards) — allowed only in files listed in
#                     scripts/check-zero-id-apis.allowlist
#
# The allow-list is intentionally empty in the Zero-ID SDK today.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

allowlist_file="scripts/check-zero-id-apis.allowlist"
allowed_files=()
if [[ -f "$allowlist_file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        allowed_files+=("$line")
    done < "$allowlist_file"
fi

is_allow_listed() {
    local rel="$1" entry
    for entry in "${allowed_files[@]}"; do
        [[ "$entry" == "$rel" ]] && return 0
    done
    return 1
}

# Required-reason patterns may only appear in allow-listed files.
required_reason=(
    "systemUptime"
    "mach_absolute_time"
    "creationDate"
    "modificationDate"
    "volumeAvailableCapacity"
    "activeKeyboards"
)
is_required_reason() {
    local pattern="$1" entry
    for entry in "${required_reason[@]}"; do
        [[ "$entry" == "$pattern" ]] && return 0
    done
    return 1
}

never=(
    "UserDefaults"
    "FileManager"
    "SecItem"
    "SecKey"
    "Keychain"
    "identifierForVendor"
    "advertisingIdentifier"
    "ASIdentifierManager"
)

file_count=0
for file in $(find Sources -name '*.swift' -type f | sort); do file_count=$((file_count + 1)); done
if [[ "$file_count" -eq 0 ]]; then
    echo "Zero-ID forbidden-API check failed: no Swift sources found under Sources/." >&2
    exit 1
fi

fail=0
while IFS= read -r -d '' file; do
    rel="${file#./}"
    for pattern in "${never[@]}" "${required_reason[@]}"; do
        if ! grep -n -F -e "$pattern" "$file" >/dev/null 2>&1; then
            continue
        fi
        if is_required_reason "$pattern" && is_allow_listed "$rel"; then
            continue
        fi
        echo "::error::$rel contains forbidden API '$pattern':"
        grep -n -F -e "$pattern" "$file" | head -5
        fail=1
    done
done < <(find Sources -name '*.swift' -type f -print0)

if [[ "$fail" -ne 0 ]]; then
    echo "Zero-ID forbidden-API check failed. See above." >&2
    exit 1
fi

echo "Zero-ID forbidden-API check passed (${file_count} Swift files)."
