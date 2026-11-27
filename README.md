# PeriscopIQ Swift SDK

PeriscopIQ is a privacy-first product analytics SDK for Apple apps. It uses Swift 6 language mode and has zero external dependencies.

## Install

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/periscopiq/periscopiq-swift.git`, and add the **PeriscopIQ** library to your app target. The private repository requires GitHub access. Until a release is tagged, use the repository branch provided by the owner.

**Manual owner check.** Open a sample Xcode app with repository access, add the package by URL, and build a target that imports `PeriscopIQ`.

| Platform | Minimum |
| --- | --- |
| iOS and iPadOS | 16 |
| tvOS | 16 |
| macOS | 13 |
| watchOS | 9 |
| visionOS | 1 |

The package builds and tests on Linux. CI uses Swift 6.4 on a private Linux ARM64 runner. Apple platform builds run locally using Xcode.

## Quick start

Set the app’s **Marketing Version** (`CFBundleShortVersionString`) to a three-component version such as `1.2.3`. Configure once at launch using the app ID and write-only ingest key from PeriscopIQ.

```swift
import PeriscopIQ

PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY"
)

PeriscopIQ.view("home")
PeriscopIQ.feature("search")
PeriscopIQ.event("checkout.completed")
PeriscopIQ.info("theme", "dark")
PeriscopIQ.info("onboarding_completed", true)

var measurement = ValueOptions()
measurement.unit = "ms"
measurement.params = ["cached": .boolean(false)]
PeriscopIQ.value("checkout.elapsed", 125.5, options: measurement)
```

Tracking calls are synchronous and safe from any thread. Calls made before configuration are dropped with a fixed diagnostic. Use lowercase event names that begin with a letter and contain only letters, digits, underscores, or periods. Use up to 10 parameters with trimmed keys of 1–32 UTF-16 code units. String values allow up to 100 UTF-16 code units, units allow up to 32, and numbers must be finite. Use predefined names and values that contain no personal information.

The SDK flushes at 25 events, every 30 seconds, and when it receives an Apple app-background notification. On macOS it flushes when the app resigns active status. UIKit hosts request a background task assertion. The background flush has a 10-second deadline and drops outstanding data on expiration. Call `await PeriscopIQ.flush()` to wait until current events are acknowledged or dropped. The queue holds up to 10 unsent batches and drops the oldest under pressure. Transient failures receive up to five attempts, and a 429 pauses all delivery for the server’s `Retry-After` window or the full backoff delay.

## Sessions and configuration counts

The SDK starts a session when the app reaches the foreground. Custom tracking can start a session at launch or after inactivity. A foreground transition ends an existing session. Backgrounding and five minutes without a `view`, `feature`, `event`, or `value` call also end it. A normal session end queues one `session` event with duration and view-count buckets and up to 20 distinct feature names. A crash or force quit loses the in-memory state. An explicit flush leaves the current session open. To disable session summaries, set `options.sessionsEnabled = false`.

Use `info` for configuration values such as a theme or a feature flag. The first valid value for each name wins for the session, even across flushes. Use a Boolean or a predefined token matching `^[a-z0-9][a-z0-9_.-]{0,31}$`. Invalid values are dropped with `E_INFO_VALUE` in debug diagnostics. Info calls leave the inactivity timer of an existing session alone.

## Automatic lifecycle events

| Event | Default | When it runs |
| --- | --- | --- |
| `app.launch` | On | `cold` at startup and `warm` on each return after an observed background transition |
| `app.foreground` | On | When the app reaches the foreground, including a fresh startup |
| `app.firstLaunchOfVersion` | Off | First observed launch of the current version |
| `app.update` | Off | A launch with a different last-seen version, with the previous `major.minor` as `fromVersion` |

Set the corresponding flag in `options.automaticEvents` to enable or disable an event. The `app.*` namespace is reserved for the SDK. On Apple platforms the SDK uses app lifecycle notifications, with an active-state check for apps that configure after activation. On macOS, app activation and deactivation form the lifecycle boundaries. A new process starts cold when the SDK has no prior lifecycle observation.

Version events are emitted in Cohort mode only. In Cohort, the SDK takes version history only from a host-owned read-only `VersionStore` (the host owns persistence; the SDK never writes it). Zero-ID never emits `app.firstLaunchOfVersion` or `app.update`, even when a host store is supplied. Only the coarse previous version leaves the store as an event parameter. The host is responsible for updating the store across launches.

## Environment, debug, and opt-out

The explicit `options.environment` selects `.production`, `.testflight`, or `.debug`. If omitted, DEBUG builds use `.debug`. Apple release builds with a sandbox App Store receipt use `.testflight`, and other release builds use `.production`.

A `.debug` environment, `options.debug = true`, a test harness, or a SwiftUI preview captures events in memory with network delivery disabled. Version state is left alone during capture-only runs. `options.debugLogging` controls fixed diagnostics and defaults to on in DEBUG builds. Diagnostics omit the ingest key, payloads, and parameter values.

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

**Cohort** requires server approval. When a consented event first needs delivery, the SDK creates an app-scoped install value in Apple’s device-local Keychain and derives a SHA-256 hash using the app ID. The install value stays on the device. The app developer decides whether to disable consent gating with legal guidance.

```swift
var options = Options()
options.privacyMode = .cohort
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)

// Apply the current user's choice after configuration.
await PeriscopIQ.setCohortConsent(granted: true)
```

The gate defaults to on and the host reapplies consent each launch. With no grant, the SDK captures in memory with Zero-ID timestamp precision and no Cohort fields. Delivery is paused because ingest requires the approved mode and a hash on Cohort requests. A grant enables subsequent delivery.

`await PeriscopIQ.setCohortConsent(granted:)` and
`await PeriscopIQ.resetCohortIdentifier()` resolve with a fixed, payload-free
`CohortDeletionStatus` (`.deleted` / `.failed` / `.notRequired`). On `.failed`,
the host should persist the pending-deletion state and pass it back at the next
configuration via `options.pendingCohortDeletion = true` — the SDK then
re-attempts the deletion at the next grant, and re-grant is blocked until it
succeeds. The SDK itself never retains this state.

Withdrawal cancels pending delivery and deletes the SDK-managed install value.
`resetCohortIdentifier()` drops queued events and replaces the install value
while consent is active — a capture-only run (debug, test harness, preview)
never touches the real store. Server-side salt rotation limits retention
analysis to a single salt period.

Events and session state are volatile in both modes. See the privacy-manifest guidance for the app’s disclosures and the Xcode Privacy Report check. [Privacy manifest guidance](docs/privacy-manifest.md)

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
