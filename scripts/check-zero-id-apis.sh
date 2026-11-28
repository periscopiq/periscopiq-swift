#!/usr/bin/env bash
# Zero-ID mode source check (issue #116).
#
# Sensitive APIs may appear only in the file allow-listed for Cohort storage.
# Device identifiers, preferences, file storage, and required-reason APIs
# remain prohibited throughout Sources/.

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

# Cohort-storage APIs: prohibited throughout Sources/, except in the file
# allow-listed below (the Cohort identifier source). The allow-list is
# evaluated per pattern: a line names a file that may use the storage APIs.
cohort_storage=("SecItemDelete" "UserDefaults(" "identifierForVendor")

# Never allowed anywhere — advertising identifiers, system/uptime signals and
# unrelated platform APIs.
never=(
    "FileManager"
    "SecKey"
    "advertisingIdentifier"
    "ASIdentifierManager"
    "systemUptime"
    "mach_absolute_time"
    "creationDate"
    "modificationDate"
    "volumeAvailableCapacity"
    "activeKeyboards"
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
    for pattern in "${never[@]}"; do
        if ! grep -n -F -e "$pattern" "$file" >/dev/null 2>&1; then
            continue
        fi
        echo "::error::$rel contains forbidden API '$pattern':"
        grep -n -F -e "$pattern" "$file" | head -5
        fail=1
    done
    if ! is_allow_listed "$rel"; then
        for pattern in "${cohort_storage[@]}"; do
            if grep -n -F -e "$pattern" "$file" >/dev/null 2>&1; then
                echo "::error::$rel contains cohort-storage API '$pattern':"
                grep -n -F -e "$pattern" "$file" | head -5
                fail=1
            fi
        done
    fi
done < <(find Sources -name '*.swift' -type f -print0)

if [[ "$fail" -ne 0 ]]; then
    echo "Zero-ID forbidden-API check failed. See above." >&2
    exit 1
fi

echo "Zero-ID forbidden-API check passed (${file_count} Swift files)."
