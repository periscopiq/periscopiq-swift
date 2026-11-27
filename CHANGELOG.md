# Changelog

## Unreleased

- **CI (finding 1):** the self-hosted Linux job now triggers on `push` (all branches) and `workflow_dispatch` only — the `pull_request` trigger is removed so untrusted PR code cannot schedule work on the persistent runner. Pinned checkout, read-only token, no secrets.
- **Cohort deletion is awaitable (finding 2):** `setCohortConsent(granted:)` and `resetCohortIdentifier()` are async and return a fixed, payload-free `CohortDeletionStatus`. A failed deletion reports `.failed`; the host persists the pending-deletion state (`options.pendingCohortDeletion`) and passes it back at the next configuration — re-grant is blocked until the deletion succeeds, and the old seed is never reused.
- **Pre-configure withdrawal (finding 3):** a withdrawal or reset recorded before configuration is retained in memory and applied before any launch event, seed read, or send.
- **Host-owned opt-out persistence (finding 4):** the durable opt-out preference is supplied by the host at configuration via `options.optOutPreference` (before any event); `optOut()`/`optIn()` are async and resolve after the host store callback — `options.optOutStore` — has finished. The SDK never persists the preference itself.
- **Previews never send or touch the store (finding 6):** the Xcode Previews marker is read as `XCODE_RUNNING_FOR_PREVIEWS` (the older `XCODE_RUNNING_FROM_PREVIEW` is kept as a harmless fallback). Previews, debug, test-harness, and other capture-only runs never send, and never create or delete a seed — not even with an explicit `.production` environment.
- **Version events are host-fed (finding 7):** the SDK no longer persists a second Keychain item; `app.firstLaunchOfVersion` and `app.update` are never emitted in Zero-ID, even with a host store. In Cohort, version history comes only from a read-only host-supplied `VersionStore`; the SDK never writes it.
- Added consent-gated Cohort mode with app-scoped Keychain storage, SHA-256 derivation, identifier reset, and withdrawal that clears queued Cohort events. CryptoKit and the dependency-free fallback use the shared protocol vectors.
- Added automatic cold and warm launch and foreground events. Version events are individually opt-in and use consented Cohort mode with a host-supplied read-only version store. Custom events cannot use the reserved `app.*` namespace.
- Added `info` events for Boolean and short token values. The SDK captures the first valid value per name per session and rejects invalid values with a fixed diagnostic.
- Added volatile session delivery with a five-minute inactivity timeout, foreground/background boundaries, duration and view-count buckets, and up to 20 distinct features. `options.sessionsEnabled = false` disables summaries.
- Added the bundled Zero-ID privacy manifest and Cohort disclosure guidance. The storage monitor covers Zero-ID and gated Cohort, and the API check allows secure storage only in the Cohort storage file.
- Suppressed network delivery for the debug environment, explicit debug capture, previews, and test harnesses. Apple release builds retain TestFlight receipt detection. The host can override the environment and fixed diagnostic logging.
- Added the dependency-free Swift 6 package for iOS, tvOS, macOS, watchOS, and visionOS, with Linux ARM64 build and test CI.
- Added Zero-ID tracking for views, features, events, and numeric values, with coarse context, in-memory batching, lifecycle flushing, and bounded retries.
