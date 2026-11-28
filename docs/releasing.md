# Releasing and API stability

The package follows Semantic Versioning. `VERSION` is the release version and
must match the next published tag (`vMAJOR.MINOR.PATCH`). Before `1.0.0`, the
public API is still tracked: additive compatible APIs increment the minor
version, compatible fixes increment the patch version, and breaking changes
require a major-version increment. After `1.0.0`, the same rules apply without
pre-1.0 exceptions.

Every change to a public symbol is reviewed for source and behavioral
compatibility. CI runs `scripts/check-api-diff.sh <baseline>` using SwiftPM's
`swift package diagnose-api-breaking-changes`. A detected breaking change
fails unless `VERSION` has a different major version from the baseline. Add
intentional breaking changes only with an approved major bump and migration
notes; never suppress API differences without documenting the exception.

The initial API baseline is commit `90a94e8`, which predates `VERSION`; it is
treated as version `0.1.0` (major version `0`). After the first release, pass
the latest release tag (for example `v0.1.0`) instead. The workflow fetches
history so the baseline ref is available. If a baseline does not contain a
`VERSION` file, the initial baseline version remains `0.1.0`.

Run `scripts/measure-package.sh` before release. It performs a clean release
build in a temporary scratch directory and checks these ceilings: **120
seconds** for the build and **8 MiB** total for the package's compiled object
and Swift module artifacts. This is a package-level regression guard, not a
substitute for measuring the final app binary or startup time on supported
Apple devices.

Run `scripts/check-docc.sh` on the Apple build machine to convert the DocC
catalog with `xcrun docc`. It deliberately adds no DocC plugin or package
dependency. Tags and GitHub releases are owner actions; this repository
change creates neither.
