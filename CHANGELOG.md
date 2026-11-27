# Changelog

## Unreleased

- Added consent-gated Cohort mode with app-scoped Keychain storage, SHA-256 derivation, identifier reset, and withdrawal that clears queued Cohort events. CryptoKit and the dependency-free fallback use the shared protocol vectors.
- Added automatic cold and warm launch and foreground events. Version events are individually opt-in and use consented Cohort storage or a host version store. Custom events cannot use the reserved `app.*` namespace.
- Added `info` events for Boolean and short token values. The SDK captures the first valid value per name per session and rejects invalid values with a fixed diagnostic.
- Added volatile session delivery with a five-minute inactivity timeout, foreground/background boundaries, duration and view-count buckets, and up to 20 distinct features. `options.sessionsEnabled = false` disables summaries.
- Added the bundled Zero-ID privacy manifest and Cohort disclosure guidance. The storage monitor covers Zero-ID and gated Cohort, and the API check allows secure storage only in the Cohort storage file.
- Suppressed network delivery for the debug environment, explicit debug capture, previews, and test harnesses. Apple release builds retain TestFlight receipt detection. The host can override the environment and fixed diagnostic logging.
- Added host-owned opt-out persistence through `options.optOutStore`.
- Added the dependency-free Swift 6 package for iOS, tvOS, macOS, watchOS, and visionOS, with Linux ARM64 build and test CI.
- Added Zero-ID tracking for views, features, events, and numeric values, with coarse context, in-memory batching, lifecycle flushing, and bounded retries.
