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

## Sessions

By default the SDK emits a `session` event at the end of each volatile in-memory session — one per foreground period, ended by a 5-minute inactivity timeout, background notification, or explicit session end. Session state lives only in memory; it is never persisted or logged. Set `options.sessionsEnabled = false` to disable session delivery (useful while the host app is pending ingest support for session events).

## Environment detection

The `environment` option selects the wire-schema environment tag (`production` / `testflight` / `debug`). When it is `nil` (the default) the SDK detects it:

- **DEBUG builds** — `.debug`
- **Release builds on Apple platforms** — `.testflight` when `Bundle.main.appStoreReceiptURL` ends in `sandboxReceipt`, otherwise `.production`
- **Linux** — `.production` (Linux builds never detect environments; they always send the configured tag)

The environment is never inferred from device or network signals. DEBUG builds send tagged `debug` traffic by default; pass `options.debug = true` to suppress sending entirely (events are captured in memory and surfaced via debug logging only, with no network call). A run inside an XCTest/Swift Testing harness or a SwiftUI preview is suppressed by default on Apple platforms. The environment tag is never re-inferred between launches — it is resolved once, at configure time.

## Debug and opt-out

Debug builds and test runs can be suppressed without network access. `options.debug = true` captures events in memory and surfaces them via debug logging only. `options.debugLogging` (`nil` by default) enables or disables fixed diagnostic lines — on in DEBUG builds, off in release builds. Diagnostics never include the ingest key, request bodies, payloads or parameter values.

`PeriscopIQ.optOut()` stops sending and discards buffered events for the current process. When an `OptOutStore` is installed via `options.optOutStore`, the preference is persisted through that host-owned hook at launch (loaded in `configure`) and on every `optOut`/`optIn` transition. Without a store, the choice is process-scoped only — reapply it at launch. `PeriscopIQ.optIn()` resumes sending. The host is responsible for persisting the choice (and for consent); the SDK itself never stores anything.

## Privacy modes

- **Zero-ID** is the default. The SDK keeps events and opt-out state in memory, rounds generated timestamps down to whole minutes, and rejects explicit timestamps that fall between minutes. It never writes events or preferences to disk, UserDefaults, or Keychain; the bundled `PrivacyInfo.xcprivacy` declares no tracking, no tracking domains, and no collected data types; the source check `scripts/check-zero-id-apis.sh` forbids UserDefaults/FileManager/Keychain/identifier and required-reason APIs in `Sources/`; and the Apple-only storage-monitor tests snapshot UserDefaults plus Library/Caches/tmp before/after a full SDK lifecycle. The context contains only platform, OS major version, device class, app version, and locale. The SDK drops events when required context is unavailable.
- **Cohort** requires server approval and is reserved for issue #117. This version rejects Cohort configuration. See [docs/privacy-manifest.md](docs/privacy-manifest.md) for the on-device install-value guidance and the consent caveat before enabling Cohort mode.

Call `PeriscopIQ.optOut()` to cancel delivery and discard buffered events for the current process. The Zero-ID no-write requirement takes precedence over the cross-SDK preference-persistence requirement: any persistence of the opt-out preference is the host app's choice, not the SDK's.

See [docs/privacy-manifest.md](docs/privacy-manifest.md) for the privacy manifest details and the manual owner step (Xcode Privacy Report).

## Verify locally

Run `scripts/check-no-deps.sh`, `scripts/check-zero-id-apis.sh`, `swift build`, and `swift test --parallel`. For Apple builds, run `xcodebuild -scheme PeriscopIQ -destination 'generic/platform=iOS' build` and repeat for tvOS, macOS, watchOS, and visionOS.
