# Contributing

## CI

GitHub Actions runs on a private self-hosted Linux ARM64 runner with Swift 6.4 (installed via swiftly in the runner user's home). The workflow triggers on **`push` (all branches) and `workflow_dispatch` only — never `pull_request`**.

Why no `pull_request` trigger: a `pull_request` run takes its workflow from the PR merge ref, so a fork PR can alter the workflow and schedule jobs on a persistent runner. PR heads are still covered — the branch push run's status reports on the PR.

Rules: every action pinned by a full commit SHA (`actions/checkout` only if needed), `permissions: contents: read`, no secrets.

## Local verification

- `scripts/check-no-deps.sh` — zero external dependencies
- `scripts/check-zero-id-apis.sh` — Zero-ID source allow-list
- `swift build` and `swift test` on this Mac (keep the code Linux-safe)
- Apple builds locally (not a CI gate): `xcodebuild -scheme PeriscopIQ -destination 'generic/platform=iOS' build` and the tvOS, macOS, watchOS, and visionOS equivalents

## Commits and issues

Never commit or push without an explicit request. Tracked work belongs on issues; keep each pull request scoped to one issue.
