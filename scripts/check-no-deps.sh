#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
manifest="$(swift package "$@" dump-package)"
python3 -c '
import json
import sys

if json.load(sys.stdin)["dependencies"]:
    sys.exit("Package.swift declares external Swift package dependencies.")
' <<< "$manifest"
