#!/bin/zsh
# Generic builds for the five Apple platforms, plus (PQ_SIM_TEST=1) the test suite on an iOS Simulator.
# Run this on the build Mac (studio), not the development Mac — see CONTRIBUTING.md.
set -u
cd "$(dirname "$0")/.." || exit 2
DD=${PQ_DERIVED_DATA:-$HOME/code/.dd-periscopiq-swift}
rc=0
for p in iOS tvOS macOS watchOS visionOS; do
  if xcodebuild -scheme PeriscopIQ -destination "generic/platform=$p" -derivedDataPath "$DD" build -quiet > "/tmp/pq-xcb-$p.log" 2>&1; then
    echo "$p OK"
  else
    echo "$p FAILED"; tail -20 "/tmp/pq-xcb-$p.log"; rc=1
  fi
done
if [ "${PQ_SIM_TEST:-0}" = 1 ]; then
  SIM=${PQ_SIM_NAME:-iPhone 17 Pro}
  if xcodebuild test -scheme PeriscopIQ -destination "platform=iOS Simulator,name=$SIM" -derivedDataPath "$DD" -quiet > /tmp/pq-xcb-simtest.log 2>&1; then
    echo "iOS Simulator tests OK"
  else
    echo "iOS Simulator tests FAILED"; tail -30 /tmp/pq-xcb-simtest.log; rc=1
  fi
fi
exit $rc
