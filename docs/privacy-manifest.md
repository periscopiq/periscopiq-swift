# Apple privacy manifest guidance

## Zero-ID

The package ships `PrivacyInfo.xcprivacy` as a SwiftPM resource. It declares no tracking, no tracking domains, no collected data types, and no required-reason API access. The SDK keeps events and session state in memory. If the app supplies an opt-out preference at configuration (`options.optOutPreference`) or a version-store hook, the app controls its own persistence and declarations. The SDK never persists the opt-out preference or a version item itself.

For an app that integrates the package, generate Xcode’s Privacy Report from an archive and confirm the SDK manifest is included and the combined report reflects the app’s data collection and APIs.

## Cohort

Cohort requires server approval for the app. In Cohort mode the SDK resolves the platform identifier lazily at first delivery (never Zero-ID, never in capture-only runs) and derives the cohort hash on the device:

- **iOS, tvOS, visionOS:** `UIDevice.current.identifierForVendor` (IDFV). If IDFV is not yet available (before the first unlock), the SDK falls back to a fixed string derived from the platform and the app version — `<platform>-fallback-<appVersion>` — documented as not unique per user until IDFV resolves.
- **watchOS:** `WKInterfaceDevice.current().identifierForVendor`, with the same `<platform>-fallback-<appVersion>` fallback.
- **macOS:** a random UUID, generated once and persisted in a UserDefaults suite scoped to the app ID (`app.periscopiq.swift.<appID>`).
- **Linux / other:** a static string derived from the platform and the app version — `<platform>-static-<appVersion>` — documented as not unique per user.

An optional `setUserIdentifier(_:)` lets the app supply a cross-device identity; `nil` reverts to the platform default. The raw identifier — and the optional app-supplied `clientSalt` — never leave the device. Only the hash leaves, derived as `cohortHash = hex(SHA-256(utf8(identifier + clientSalt)))` (64 lowercase hex), mixed with the app ID server-side into the stored salted hash.

On first run in Cohort mode the SDK performs a one-time deletion of any legacy PeriscopIQ Keychain seed item (the removed random-install-value storage). The identifier source is not read after that — it is never re-created in Zero-ID.

### Cohort identifiers in App Store disclosures

Cohort apps must declare the cohort identifier in their privacy-manifest and App Store disclosures as:

- **Identifiers → Device ID / User ID for Analytics** (the exact mapping is counsel’s call — proposed position, not final) — the cohort hash is a pseudonymous, app-scoped identifier, not linked to a person;
- **Tracking:** **not used for tracking** — the cohort hash is not an advertising identifier and must not be declared as tracking;
- purposes: App Functionality and Analytics (app performance).

The actual `PrivacyInfo.xcprivacy` contents remain the app’s decision (tracked with the owner’s #116 work) — this document describes what a Cohort app must declare, not the manifest contents themselves.

Opting into automatic version events is enabled in Cohort mode only. The SDK takes the last seen app version exclusively from a read-only host-supplied `VersionStore` — the host owns persistence (the SDK never writes it, and never stores a second Keychain item). The host is responsible for updating the store across launches. Only the coarse previous `major.minor` leaves the store as the update parameter. Zero-ID never emits `app.firstLaunchOfVersion` or `app.update`, even when a host store is supplied.

The consent gate is gone. The collection kill switch is the per-app `preConsentCollection` option: `.anonymous` (default) sends normally; `.none` sends nothing until the app explicitly enables collection via `PeriscopIQ.enableCollection()`. The durable switch is host-owned — the SDK never persists it. Opt-out (`PeriscopIQ.optOut()`) stops all sending; the host owns the durable preference.

For a Cohort integration, review the app’s privacy manifest and App Store disclosures with counsel. Cover the transmitted cohort hash and analytics data, their purposes and linkage, and any required-reason APIs used by host-owned persistence. Generate a fresh Xcode Privacy Report for that integration and reconcile it with the app’s actual behavior.

## Platform verification

Device-local storage (Keychain deletion, UserDefaults suite, IDFV) is specific to Apple. Verify the actual behavior with the signed app on the platforms you ship. The Linux build exercises the lifecycle through injected seams and the dependency-free SHA-256.
