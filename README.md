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

var measurement = ValueOptions()
measurement.unit = "ms"
measurement.params = ["cached": .boolean(false)]
PeriscopIQ.value("checkout.elapsed", 125.5, options: measurement)
```

Tracking calls are synchronous and safe from any thread. Calls made before configuration are dropped with a fixed diagnostic. Use lowercase event names that begin with a letter and contain only letters, digits, underscores, or periods. Use up to 10 parameters with trimmed keys of 1–32 UTF-16 code units. String values allow up to 100 UTF-16 code units, units allow up to 32, and numbers must be finite. Use predefined names and values that contain no personal information.

The SDK flushes at 25 events, every 30 seconds, and when it receives an Apple app-background notification. On macOS it flushes when the app resigns active status. UIKit hosts request a background task assertion. The background flush has a 10-second deadline and drops outstanding data on expiration. Call `await PeriscopIQ.flush()` to wait until current events are acknowledged or dropped. The queue holds up to 10 unsent batches and drops the oldest under pressure. Transient failures receive up to five attempts, and a 429 pauses all delivery for the server’s `Retry-After` window or the full backoff delay.

Set `options.environment` to `.testflight` with a TestFlight ingest key for pre-release traffic. Production defaults to `ingest.periscopiq.com`. TestFlight defaults to `ingest.staging.periscopiq.com`. To target another deployment, set `options.endpoint` to its HTTPS `/v1/ingest` URL. Set `options.debug = true` or `options.environment = .debug` for local capture. Detected test harnesses also suppress delivery. Debug diagnostics use fixed messages and omit event data, request bodies, and keys.

## Privacy modes

- **Zero-ID** is the default. The SDK keeps events and opt-out state in memory, rounds generated timestamps down to whole minutes, and rejects explicit timestamps that fall between minutes. It never writes events or preferences to disk, UserDefaults, or Keychain. The context contains only platform, OS major version, device class, app version, and locale. The SDK drops events when required context is unavailable. Linux builds exercise the core with injected context. The production SDK drops Linux events because it cannot determine device class reliably.
- **Cohort** requires server approval and is reserved for issue #117. This version rejects Cohort configuration.

Call `PeriscopIQ.optOut()` to cancel delivery and discard buffered events for the current process. Call `PeriscopIQ.optIn()` to resume. If your app already manages consent, reapply its existing choice at launch before tracking. The Zero-ID no-write requirement takes precedence over the cross-SDK preference-persistence requirement.

The SDK can encode the shared session fixture in tests. Session delivery is pending ingest support because the checked-out server schema currently accepts only `view`, `feature`, `event`, and `value`.

## Verify locally

Run `scripts/check-no-deps.sh`, `swift build`, and `swift test --parallel`. For Apple builds, run `xcodebuild -scheme PeriscopIQ -destination 'generic/platform=iOS' build` and repeat for tvOS, macOS, watchOS, and visionOS.
