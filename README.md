# PeriscopIQ Swift SDK

[![Swift CI](https://github.com/periscopiq/periscopiq-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/periscopiq/periscopiq-swift/actions/workflows/ci.yml)
[![MIT License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

PeriscopIQ is a privacy-first product analytics SDK for Apple apps. It uses Swift 6 language mode and has zero external dependencies.

## Install

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/periscopiq/periscopiq-swift.git`, pin **Up to Next Major Version** `from: "0.1.0"`, and add the **PeriscopIQ** library to your app target.

**Manual check.** Open a sample Xcode app, add the package by URL, and build a target that imports `PeriscopIQ`.

| Platform | Minimum |
| --- | --- |
| iOS and iPadOS | 16 |
| tvOS | 16 |
| macOS | 13 |
| watchOS | 9 |
| visionOS | 1 |

The package builds and tests on Linux. CI uses Swift 6.4.3 on GitHub-hosted `ubuntu-latest`. Apple platform builds run locally using Xcode.

## Quick start

See the [full quickstart](docs/quickstart.md) for setup, privacy guidance, and event verification.

Add the package in Xcode using this URL:

<!-- BEGIN QUICKSTART:install -->
```text
https://github.com/periscopiq/periscopiq-swift.git
```
<!-- END QUICKSTART:install -->

Set the app’s **Marketing Version** (`CFBundleShortVersionString`) to a three-component version such as `1.2.3`. Configure once at launch using your app ID and write-only ingest key:

<!-- BEGIN QUICKSTART:configure -->
```swift
import PeriscopIQ

var options = Options()
options.privacyMode = .zeroId // Use .cohort only if PeriscopIQ has enabled it for your app.
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)
```
<!-- END QUICKSTART:configure -->

Send your first event:

<!-- BEGIN QUICKSTART:first-event -->
```swift
PeriscopIQ.event("checkout.completed")
```
<!-- END QUICKSTART:first-event -->

Tracking calls are synchronous and safe from any thread. Calls made before configuration are dropped with a fixed diagnostic. Use lowercase event names that begin with a letter and contain only letters, digits, underscores, or periods. Use up to 10 parameters with trimmed keys of 1–32 UTF-16 code units. String values allow up to 100 UTF-16 code units and unit tokens must match `^[a-z][a-z0-9_]{0,15}$`. Done correctly, numbers follow the ingest number policy: integers below 2^24 (16,777,216) and non-integer floats with |v| ≤ 1e12 — integers larger than that look like identifiers (phone numbers, IPv4-as-integer) and are rejected as events. Events that violate these rules are dropped with a debug diagnostic instead of sent. Use predefined names and values that contain no personal information.

**Number conventions:** send durations in **seconds** (unit `s` — integers cover up to ~194 days; fractions such as `0.25` give sub-second precision), not milliseconds, which fail the 2^24 integer ceiling after ~4.6 hours. Send sizes in `kb` or `mb`, and money in minor units only when it stays below 2^24 (otherwise major units with fractions).

The SDK flushes at 25 events, every 30 seconds, and when it receives an app-background / visibility-hide transition. UIKit hosts request a background task assertion first — the session end and the flush are submitted as one ordered operation, and the assertion is dropped if no execution time is granted. The background flush has a 10-second deadline; on expiration only the batches that flush covered are dropped — later foreground events and the new session survive. On macOS it flushes when the app hides or becomes occluded (not on focus loss). Call `await PeriscopIQ.flush()` to wait until current events are acknowledged or dropped. The queue holds up to 10 unsent batches and drops the oldest under pressure. Transient failures receive up to five attempts, and a 429 pauses all delivery for the server’s `Retry-After` window (capped at 24 hours) or the full backoff delay.

## Sessions and configuration counts

The SDK starts a session when the app reaches the foreground. Custom tracking can start a session at launch or after inactivity. A foreground transition ends an existing session. Backgrounding and five minutes without a `view`, `feature`, `event`, or `value` call also end it. A normal session end queues one `session` event with duration and view-count buckets and up to 20 distinct feature names. A crash or force quit loses the in-memory state. An explicit flush leaves the current session open. To disable session summaries, set `options.sessionsEnabled = false`.

All timestamps — wire timestamps, session boundaries and the session duration bucket — are stamped at ingress, when the call is made, not at pipeline-processing time, so a backlog never shifts a session boundary. Duration buckets use monotonic elapsed time (never the wall clock), and the inactivity expiration is serialized in the command queue with the rest of the commands, so a track call submitted before the cutoff is processed before the expiration that would end its session.

Use `info` for configuration values such as a theme or a feature flag. The first valid value for each name wins for the session, even across flushes. Use a Boolean or a predefined token matching `^[a-z0-9][a-z0-9_.-]{0,31}$`. Invalid values are dropped with `E_INFO_VALUE` in debug diagnostics. Info calls leave the inactivity timer of an existing session alone.

At most **100 distinct info names** are admitted per session. A further distinct name is dropped with the fixed diagnostic `Info dropped (admission cap reached).`; the dedup set itself is bounded for the session's lifetime. Malformed calls are diagnostics, not tracking events, and never consume the 1,000-command mailbox budget that valid tracking commands share.

## Transition flows

Use `PeriscopIQ.transition(flow:from:to:options:)` for aggregate-only stage→stage edges inside one named flow — e.g. a gameplay funnel `home → mode_select → lobby → game_started`. Each call records one edge; the server aggregates daily counts and draws the Sankey graph.

- `flow` — the flow namespace, 1–48 chars matching `^[a-z][a-z0-9_-]{0,47}$`.
- `from` / `to` — the stage names, 1–64 chars matching `^[a-z][a-z0-9_.]{0,63}$`.
- `options.stepIndex` — optional integer 1–20 (the position in the flow).
- `options.params` — at most 2 low-cardinality segmentation params; keys match `^[A-Za-z][A-Za-z0-9_.-]{0,31}$` and are trimmed; values are strings of at most 100 UTF-16 code units, finite numbers (integers below 2^24, non-integer floats with |v| ≤ 1e12), or booleans.

A `transition` event is aggregate-only by design: it never carries a name, a session sequence number, or a cohort hash in Zero-ID mode. In Cohort mode the SDK carries the derived cohort hash it already derives for other events. Identifier heuristics run on `flow`, `from`, `to`, and `params` — identifier-like values are dropped with `E_PII_REJECTED`. Malformed input is dropped with a fixed diagnostic, never sent. Transitions are not session activity: they never start, end, or extend a session.

```swift
var options = TransitionOptions()
options.stepIndex = 2
options.params = ["mode": .string("lan_party")]
PeriscopIQ.transition(flow: "gameplay", from: "lobby", to: "game_started", options: options)
```

## Automatic lifecycle events

| Event | Default | When it runs |
| --- | --- | --- |
| `app.launch` | On | `cold` once per process start (at configuration time) |
| `app.foreground` | On | When the app reaches the foreground, including a fresh startup |
| `app.firstLaunchOfVersion` | Off | First observed launch of the current version |
| `app.update` | Off | A launch with a different last-seen version, with the previous `major.minor` as `fromVersion` |

Set the corresponding flag in `options.automaticEvents` to enable or disable an event. The `app.*` namespace is reserved for the SDK. On Apple platforms the SDK uses app lifecycle notifications, with an active-state check for apps that configure after activation. On macOS, hide and occlusion transitions — not focus loss — form the lifecycle boundaries, and the active-state check reads the visibility state. A new process starts cold when the SDK has no prior lifecycle observation.

Version events (`app.firstLaunchOfVersion` and `app.update`) work in both Cohort and Zero-ID modes when the host app explicitly opts in via `options.automaticEvents` and supplies a read-only `VersionStore` (the host owns persistence; the SDK never writes it). Zero-ID SDKs perform zero durable storage and emit no wire identifiers; without a host-supplied `VersionStore`, Zero-ID never emits `app.firstLaunchOfVersion` or `app.update`. Only the coarse previous `major.minor` version leaves the store as an event parameter. The host is responsible for updating the store across launches and for any ePrivacy/storage disclosure of its own state.

## Diagnostics

Diagnostics are individually disabled by default. Enable only the collectors the app needs with `options.diagnostics`; the server's `diagnostics_enabled` setting must also be on. `PeriscopIQ.measure(operation:)` records a fixed duration bucket, and `PeriscopIQ.error(_:)` reports only bounded domain, type, and code tokens. Descriptions, user info, paths, and stack traces are never included. Diagnostics are volatile in Zero-ID and are never persisted. See [docs/diagnostics.md](docs/diagnostics.md) for all switches, histogram buckets, and the overhead budget.

## Environment, debug, and opt-out

The explicit `options.environment` selects `.production`, `.testflight`, or `.debug`. If omitted, DEBUG builds use `.debug`. Other builds read the coarse StoreKit App Store environment — `.production` → `.production`, `.sandbox` (TestFlight) → `.testflight`, `.xcode` → `.debug` — and fall back to `.production` when it cannot be read (unit-test runs, non-App-Store installs). The receipt-based heuristic is no longer used.

DEBUG builds send events to the selected environment and mark each batch with `"test": true` by default. `options.testMode` can override this: `nil` (default) means automatic from the build (`true` in DEBUG, `false` otherwise), and explicit `true`/`false` values enable or disable the marker. Release builds are not test traffic even on a simulator or in TestFlight unless the app explicitly sets `testMode = true`. Test mode does not change `environment`.

The `.debug` environment sends normally. `options.debug = true` remains an explicit capture-only switch; XCTest runs and SwiftUI previews are also capture-only and make no network requests. Version state is left alone during capture-only runs. `options.debugLogging` controls fixed diagnostics and defaults to on in DEBUG builds. Diagnostics omit the ingest key, payloads, and parameter values.

`await PeriscopIQ.optOut()` stops delivery and discards queued events.
`await PeriscopIQ.optIn()` resumes it. Both resolve after the host opt-out
store callback — if any — has finished. The durable opt-out preference is
**host-owned**: the host loads it from its own storage and passes it at
configuration via `options.optOutPreference` (applied before any event or
send). `options.optOutStore` is the host-owned save callback invoked after
each transition. The SDK never persists the preference itself — in Zero-ID it
writes nothing to disk, UserDefaults, or Keychain.

## Privacy modes

**Zero-ID** is the default. The SDK writes nothing to disk, UserDefaults, or Keychain. It rounds generated timestamps down to whole minutes and drops explicit timestamps between minutes. The only context fields are platform, OS major version, device class, app version, and locale. Delivery requires valid context. The Linux core builds and tests with injected context, lifecycle signals, and transport.

**Cohort** requires server approval. In Cohort mode the SDK resolves the platform identifier lazily at first delivery — IDFV on iOS/tvOS/visionOS (`UIDevice.current.identifierForVendor`) and watchOS (`WKInterfaceDevice.current().identifierForVendor`) with a fixed `<platform>-fallback-<appVersion>` string when IDFV is not yet available, a generated UUID in an app-ID-scoped UserDefaults suite on macOS, and a static `<platform>-static-<appVersion>` string on Linux — and derives the cohort hash on the device as `cohortHash = hex(SHA-256(utf8(identifier + clientSalt)))` (64 lowercase hex). The raw identifier never leaves the device; only the hash is sent. The configured `clientSalt` (optional, ≤ 64 chars, empty by default) is mixed in — pass one through `options.clientSalt` and you can rotate the hash with a new salt without touching the platform identifier.

An optional cross-device identity is available with `PeriscopIQ.setUserIdentifier(_:)` — `nil` reverts to the platform default. Zero-ID never reads or creates the identifier source at all.

On first run in Cohort mode the SDK performs a one-time deletion of any legacy PeriscopIQ Keychain seed item (the removed random-install-value storage). The raw identifier is never read after that.

```swift
var options = Options()
options.privacyMode = .cohort
options.clientSalt = "my-optional-app-salt" // ≤ 64 chars, empty by default
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)

// Optional cross-device identity — pass nil to revert to the platform default.
PeriscopIQ.setUserIdentifier("app-scoped-user-id")
```

The collection kill switch is the per-app `preConsentCollection` option: `.anonymous` (default) sends normally; `.none` sends nothing — events are dropped, not buffered — until the app explicitly enables collection via `await PeriscopIQ.enableCollection()`. The durable switch is host-owned; the app persists it and passes it back at the next configuration. `.none` is not a consent mechanism — it is a kill switch for strict jurisdictions. Opt-out (`await PeriscopIQ.optOut()`) stops all sending and is also host-owned. `enableCollection()` only re-enables delivery; it does not resume an opt-out.

Events and session state are volatile in both modes.

## Privacy

The bundled `PrivacyInfo.xcprivacy` declares no tracking, no tracking domains, and Product Interaction for Analytics (not linked, not tracking). It does not declare Cohort-only Device ID or UserDefaults access.

- **Zero-ID:** no data linked to the user, no tracking, no Device ID.
- **Cohort:** additionally Device ID for Analytics — not linked to the user's identity, not used for tracking. Add `NSPrivacyCollectedDataTypeDeviceID` to your app's manifest. macOS Cohort apps also add the UserDefaults `CA92.1` required-reason declaration.
- The SDK sends the language and, when available, region from the device's `Locale.current` in `locale`. The server uses that locale region as the coarse region dimension; it falls back to the request's country code (the IP itself is never stored) only when the locale carries no region.
- Diagnostics are off by default and app-enabled. When enabled, launch/hang/duration buckets are Performance Data and sanitized explicit errors are Other Diagnostic Data; these are not default-declared in the bundled manifest. Apps that enable diagnostics should declare the applicable data types in their own manifest and privacy answers.

No ATT prompt is needed in either mode. Full App Store answers and a copy-paste snippet: [docs/privacy-manifest.md](docs/privacy-manifest.md).

## Privacy and audit

Read the [privacy guarantees](https://docs.periscopiq.com/privacy/guarantees/) and [privacy-label guidance](https://docs.periscopiq.com/privacy/privacy-labels/), along with this SDK's [privacy manifest guidance](docs/privacy-manifest.md). Audit coverage includes [StorageTests](Tests/PeriscopIQTests/StorageTests.swift), [StorageGuardTests](Tests/PeriscopIQTests/StorageGuardTests.swift), [PrivacyManifestTests](Tests/PeriscopIQTests/PrivacyManifestTests.swift), [ConformanceDriverTests](Tests/PeriscopIQTests/ConformanceDriverTests.swift), and the [zero-ID API check](scripts/check-zero-id-apis.sh).

## Verify locally

Run `scripts/check-no-deps.sh`, `scripts/check-zero-id-apis.sh`, `swift build`, and `swift test --parallel`. For Apple builds, run `scripts/apple-builds.sh` on the build Mac (it runs the generic `xcodebuild` build for iOS, tvOS, macOS, watchOS and visionOS; `PQ_SIM_TEST=1` also runs the tests on an iOS Simulator). See [CONTRIBUTING.md](CONTRIBUTING.md) for which Mac that is.

## CI

GitHub Actions is Linux-only, on a private self-hosted runner
(`[self-hosted, Linux, ARM64, periscopiq-swift]`) with Swift 6.4 installed via
swiftly. The workflow triggers on `push` (all branches) and `workflow_dispatch`
only — never `pull_request`. A `pull_request` run takes its workflow from the
PR merge ref, so a fork PR could alter the workflow and schedule the job on a
persistent runner. PR heads are covered through the branch push's status. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

The PeriscopIQ Swift SDK is released under the [MIT License](LICENSE). The PeriscopIQ hosted service is not open source.
