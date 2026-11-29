#!/usr/bin/env bash
# Storage-free privacy guard (G6): no device identifiers or device storage APIs.
#
# Cohort-only identifier/storage APIs (the UserDefaults suite on macOS, IDFV,
# the legacy Keychain-seed deletion) may appear only in files listed in
# scripts/check-zero-id-apis.allowlist. Everything else is forbidden throughout
# Sources/, including in allowlisted files. Comment-only lines are ignored.

set -euo pipefail

script_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="${1:-$script_root}"
root="$(cd "$root" && pwd)"
source_root="$root/Sources"
allowlist_file="$root/scripts/check-zero-id-apis.allowlist"
if [[ ! -f "$allowlist_file" ]]; then allowlist_file="$script_root/scripts/check-zero-id-apis.allowlist"; fi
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
    local entry
    for entry in "${allowed_files[@]+"${allowed_files[@]}"}"; do
        [[ "$entry" == "$1" ]] && return 0
    done
    return 1
}

if [[ ! -d "$source_root" ]]; then
    echo "Storage-free privacy guard failed: missing Sources/ under '$root'." >&2
    exit 1
fi

cohort_only=(
    'UserDefaults[[:space:]]*(\.|\()'
    'identifierForVendor'
    'SecItem(Add|CopyMatching|Update|Delete)'
)

forbidden=(
    'advertisingIdentifier|ASIdentifierManager|IDFA'
    'DCDevice|DeviceCheck'
    'FileManager|FileHandle|NSFileCoordinator|NSUbiquitousKeyValueStore|CFPreferences'
    'sqlite3_(open|exec|prepare)|CoreData|SQLite|SwiftData|ModelContext|NSPersistent(Store|Container)'
    '@(AppStorage|SceneStorage)|OutputStream|NSKeyedArchiver|PropertyListEncoder'
    '(^|[^[:alnum:]_])(open|fopen)[[:space:]]*\('
    '\.write[[:space:]]*\([[:space:]]*to:'
    'HTTPCookieStorage|HTTPCookie|URLCache'
    'localStorage|sessionStorage|IndexedDB|SharedPreferences|AsyncStorage'
    'getifaddrs|inet_ntop|inet_pton|sockaddr_in|ipAddress|IPAddress'
    'systemUptime|mach_absolute_time|volumeAvailableCapacity|activeKeyboards'
)

file_count=0
while IFS= read -r -d '' _; do file_count=$((file_count + 1)); done < <(
    find "$source_root" -type f -name '*.swift' -print0
)
if [[ "$file_count" -eq 0 ]]; then
    echo "Storage-free privacy guard failed: no Swift sources found under Sources/." >&2
    exit 1
fi

fail=0
while IFS= read -r -d '' file; do
    rel="${file#"$root"/}"
    code="$(grep -vE '^[[:space:]]*//' "$file" || true)"
    patterns=("${forbidden[@]}")
    if ! is_allow_listed "$rel"; then patterns+=("${cohort_only[@]}"); fi
    for pattern in "${patterns[@]}"; do
        if grep -En "$pattern" <<< "$code" >/dev/null 2>&1; then
            echo "::error::$rel contains forbidden storage or identifier API:"
            grep -En "$pattern" <<< "$code" | sed -n '1,5p'
            fail=1
        fi
    done
done < <(find "$source_root" -type f -name '*.swift' -print0)

if [[ "$fail" -ne 0 ]]; then
    echo "Storage-free privacy guard failed. See above." >&2
    exit 1
fi

echo "Storage-free privacy guard passed (${file_count} Swift files)."
