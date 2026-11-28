#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
python3 - <<'PY'
import hashlib
from pathlib import Path

fixtures = Path("Tests/ConformanceFixtures")
digest, filename = (fixtures / "scenarios.sha256").read_text().strip().split(maxsplit=1)
actual = hashlib.sha256((fixtures / filename).read_bytes()).hexdigest()
if actual != digest:
    raise SystemExit("Conformance scenario fixture checksum mismatch.")
print("Conformance scenario fixture checksum passed.")
PY
