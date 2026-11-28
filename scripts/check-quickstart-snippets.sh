#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
python3 - <<'PY'
import re
from pathlib import Path

source = Path("Examples/Quickstart/Sources/Quickstart/main.swift").read_text()

def source_snippets():
    matches = {}
    pattern = re.compile(
        r"// BEGIN QUICKSTART:([a-z-]+)\n(.*?)// END QUICKSTART:\1",
        re.DOTALL,
    )
    for match in pattern.finditer(source):
        body = match.group(2).rstrip("\n")
        if match.group(1) == "install":
            body = "\n".join(line.removeprefix("// ") for line in body.splitlines())
        matches[match.group(1)] = body
    return matches

canonical = source_snippets()
expected = {"install", "configure", "first-event"}
if set(canonical) != expected:
    raise SystemExit(f"Quickstart source markers differ: {sorted(canonical)}")

for document in (Path("README.md"), Path("docs/quickstart.md")):
    text = document.read_text()
    markers = re.compile(
        r"<!-- BEGIN QUICKSTART:([a-z-]+) -->\n(.*?)<!-- END QUICKSTART:\1 -->",
        re.DOTALL,
    )
    found = {}
    for match in markers.finditer(text):
        code = re.search(r"```(?:swift|text)\n(.*?)\n```", match.group(2), re.DOTALL)
        if code is None:
            raise SystemExit(f"{document}: {match.group(1)} has no marked code block")
        found[match.group(1)] = code.group(1)
    if found != canonical:
        raise SystemExit(f"{document}: quickstart snippet regions do not match compiled sources")

print("Quickstart snippets match README.md and docs/quickstart.md.")
PY
