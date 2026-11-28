# Releasing and API stability

The package follows Semantic Versioning. `VERSION` is the release version and
must match the next published tag (`vMAJOR.MINOR.PATCH`). Before `1.0.0`, the
public API is still tracked: additive compatible APIs increment the minor
version, compatible fixes increment the patch version, and breaking changes
require a major-version increment. After `1.0.0`, the same rules apply without
pre-1.0 exceptions.

Every change to a public symbol is reviewed for source and behavioral
compatibility. CI runs `scripts/check-api-diff.sh` using SwiftPM's
`swift package diagnose-api-breaking-changes`. A detected breaking change
fails unless `VERSION` has a different major version from the baseline. Add
intentional breaking changes only with an approved major bump and migration
notes; never suppress API differences without documenting the exception.

The baseline defaults to the latest `v*` tag
(`git describe --tags --abbrev=0 --match 'v[0-9]*'`), so the gate keeps working
after major bumps; pass a ref as the first argument to override. Until the first
tag exists it falls back to commit `90a94e8`, which predates `VERSION` and is
treated as version `0.1.0` (major version `0`). The script also fails if
`VERSION` differs from the SDK version string in `WireEncoding.swift`. The
workflow fetches history and tags so the baseline ref is available. If a baseline does not contain a
`VERSION` file, the initial baseline version remains `0.1.0`.

Run `scripts/measure-package.sh` before release. It performs a clean release
build in a temporary scratch directory and checks these ceilings: **120
seconds** for the build and **8 MiB** total for the package's compiled object
and Swift module artifacts. This is a package-level regression guard, not a
substitute for measuring the final app binary or startup time on supported
Apple devices.

CI is Linux-only. Apple-only code paths (the main-thread hang monitor, the
MetricKit subscriber, the lifecycle launch hook) are compiled and verified on the
build Mac with `scripts/apple-builds.sh`; their logic (gap computation, hang
source selection, build filtering, launch skip rules) lives in pure helpers that
the Linux unit tests cover. `scripts/measure-package.sh` runs on both platforms.

Run `scripts/check-docc.sh` on the Apple build machine (it needs `xcrun` and
fails elsewhere) to convert the DocC
catalog with `xcrun docc`. It deliberately adds no DocC plugin or package
dependency. Tags and GitHub releases are owner actions; this repository
change creates neither.
