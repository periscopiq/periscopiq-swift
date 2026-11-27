# Changelog

## Unreleased

- Added Zero-ID session delivery: the SDK emits one volatile in-memory `session` event per session at the end of the session (5-minute inactivity timeout, foreground/background boundaries, or flush), with bucketed `durationBucket`/`viewsBucket`, deduplicated `features` (capped at 20), and no session identifiers. `options.sessionsEnabled = false` disables session delivery.
- Added `PrivacyInfo.xcprivacy` as a package resource declaring no tracking, no tracking domains, no collected data types and no accessed APIs, plus `docs/privacy-manifest.md` with the Cohort-mode guidance (on-device install-value seed, consent caveat — Cohort mode itself is #117) and the manual Xcode Privacy Report owner step.
- Added a Zero-ID source check (`scripts/check-zero-id-apis.sh`, wired into CI) that fails on UserDefaults/FileManager/Keychain/SecItem/identifierForVendor/advertisingIdentifier/ASIdentifierManager and on required-reason APIs outside the allow-list.
- Added a storage monitor: internal persistence seams (defaults / secured / file) that every persistence path flows through, plus a Zero-ID lifecycle test asserting zero seam invocations and (on Apple) byte-identical UserDefaults plus no SDK-named file appearing under Library/Caches/tmp.
- Added SwiftUI-preview and XCTest/Swift Testing suppression (no network requests), DEBUG-build-to-`debug`-environment mapping, TestFlight sandbox-receipt detection, and the `environment` option's explicit-override semantics. DEBUG builds send tagged `debug` traffic by default; `options.debug = true` suppresses sending entirely.
- Added host-owned opt-out persistence through the `OptOutStore` hook (`options.optOutStore`); the SDK itself stores nothing.
- Added an explicit debug-logging switch (`options.debugLogging`, default on in DEBUG builds) gating fixed diagnostic lines; diagnostics never include the ingest key, payloads or parameter values.
- Added the dependency-free Swift 6 package for iOS, tvOS, macOS, watchOS, and visionOS, with Linux ARM64 build and test CI.
- Added Zero-ID tracking for views, features, events, and numeric values, with coarse context, in-memory batching, lifecycle flushing, and bounded retries.
- Added local debug capture, and wire fixture coverage. Cohort configuration stays disabled pending #117.
