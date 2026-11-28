# Contributing

## CI

GitHub Actions runs on a private self-hosted Linux ARM64 runner with Swift 6.4 (installed via swiftly in the runner user's home). The workflow triggers on **`push` (all branches) and `workflow_dispatch` only — never `pull_request`**.

Why no `pull_request` trigger: a `pull_request` run takes its workflow from the PR merge ref, so a fork PR can alter the workflow and schedule jobs on a persistent runner. PR heads are still covered — the branch push run's status reports on the PR.

Rules: every action pinned by a full commit SHA (`actions/checkout` only if needed), `permissions: contents: read`, no secrets.

## Local verification

- `scripts/check-no-deps.sh` — zero external dependencies
- `scripts/check-zero-id-apis.sh` — Zero-ID source allow-list
- `scripts/check-api-diff.sh 90a94e8` — public API compatibility against the documented initial baseline
- `scripts/measure-package.sh` — release build time and compiled artifact thresholds
- `swift build` and `swift test` on this Mac (keep the code Linux-safe)
- `scripts/check-docc.sh` — DocC conversion on the Apple build machine (`xcrun docc`); no DocC plugin is added to the package
- Apple builds (not a CI gate): `scripts/apple-builds.sh` runs the generic `xcodebuild` build for iOS, tvOS, macOS, watchOS and visionOS; `PQ_SIM_TEST=1 scripts/apple-builds.sh` also runs the test suite on an iOS Simulator.
  - **Where (owner rule, 2026-11-27):** all Mac builds and simulator tests run on **studio** (10.0.0.90, `ssh studio`, checkout in `~/code/periscopiq-swift`), not on ultra. Use ultra only when studio is overloaded and ultra is idle. Coding agents keep running on ultra; from there, sync the working tree to studio and run the script there (the orchestrator's `apple-builds-studio.sh` wrapper does both).

## Commits and issues

Never commit or push without an explicit request. Tracked work belongs on issues; keep each pull request scoped to one issue.

## Dependencies

The SDK has zero runtime dependencies (`scripts/check-no-deps.sh`). Dependabot (`.github/dependabot.yml`) checks Swift packages and GitHub Actions weekly; review and merge its PRs manually after CI is green, never auto-merge.

See [docs/releasing.md](docs/releasing.md) for semantic-versioning, API-stability, and owner release actions.
