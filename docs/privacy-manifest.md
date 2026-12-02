# Apple privacy manifest and App Store privacy answers

## What the SDK manifest declares

The package ships `PrivacyInfo.xcprivacy` as a SwiftPM resource. It applies to the binary in every mode:

- `NSPrivacyTracking` false, no tracking domains.
- Collected data: **Product Interaction** — not linked, not tracking, purpose Analytics (every mode sends aggregate usage events).
- It does not declare **Device ID** or the **UserDefaults** accessed API. Those are Cohort-only: a Cohort app adds Device ID to its own manifest, and a macOS Cohort app also adds the UserDefaults `CA92.1` declaration for its app-scoped identifier suite.

The SDK sends the language and, when available, region from the device's `Locale.current` in its `locale` context field (for example, `en-US`). The server uses that locale region as the coarse region dimension; it falls back to the request's country code (the IP itself is never stored) only when the locale carries no region.

Diagnostics collectors are individually disabled by default and must be enabled by the app; the server's `diagnostics_enabled` setting must also be on. When enabled, launch, hang, and duration buckets are **Performance Data**; sanitized explicitly reported errors are **Other Diagnostic Data**. These types are not declared in the bundled manifest by default. Apps that enable diagnostics should reflect the applicable data types in their own privacy manifest and App Store Connect answers. See [Opt-in diagnostics](diagnostics.md) for what is sent.

The SDK keeps events and session state in memory. In Zero-ID it writes nothing to disk, UserDefaults or Keychain. The opt-out preference and version store are host-owned; the app declares any persistence it adds.

## App Store Connect answers per mode

| Question | Zero-ID | Cohort |
| --- | --- | --- |
| Product Interaction → Analytics | Yes — not linked to the user, not tracking | Yes — not linked, not tracking |
| Device ID → Analytics | No | Yes — not linked to the user's identity, not tracking |
| Data Used to Track You | None | None |
| Data Linked to You | None | None (unless you call `setUserIdentifier`, see below) |

ATT (`NSUserTrackingUsageDescription`, the tracking prompt) is not needed: nothing is used for tracking.

## Cohort identifier

Cohort requires server approval for the app. In Cohort mode the SDK resolves the platform identifier lazily at first delivery (never Zero-ID, never in capture-only runs) and derives the cohort hash on the device:

- **iOS, tvOS, visionOS:** `UIDevice.current.identifierForVendor` (IDFV). If IDFV is not yet available (before the first unlock), the SDK falls back to a fixed string derived from the platform and the app version — `<platform>-fallback-<appVersion>` — documented as not unique per user until IDFV resolves.
- **watchOS:** `WKInterfaceDevice.current().identifierForVendor`, with the same `<platform>-fallback-<appVersion>` fallback.
- **macOS:** a random UUID, generated once and persisted in a UserDefaults suite scoped to the app ID (`app.periscopiq.swift.<appID>`).
- **Linux / other:** a static string derived from the platform and the app version — `<platform>-static-<appVersion>` — documented as not unique per user.

An optional `setUserIdentifier(_:)` lets the app supply a cross-device identity; `nil` reverts to the platform default. The raw identifier — and the optional app-supplied `clientSalt` — never leave the device. Only the hash leaves, derived as `cohortHash = hex(SHA-256(utf8(identifier + clientSalt)))` (64 lowercase hex); the server stores HMAC-SHA-256 keyed with the app's per-app secret over `cohortHash + appId` (privacy-spec §3.3).

On first run in Cohort mode the SDK performs a one-time deletion of any legacy PeriscopIQ Keychain seed item (the removed random-install-value storage). The identifier source is not read after that — it is never re-created in Zero-ID.

### Cohort apps: add Device ID to your app manifest

The cohort hash is a pseudonymous, app-scoped device identifier, hashed on the device. Add this entry to your **app's** `PrivacyInfo.xcprivacy` (inside `NSPrivacyCollectedDataTypes`, alongside the Product Interaction entry that the SDK manifest already contributes):

```xml
<dict>
    <key>NSPrivacyCollectedDataType</key>
    <string>NSPrivacyCollectedDataTypeDeviceID</string>
    <key>NSPrivacyCollectedDataTypeLinked</key>
    <false/>
    <key>NSPrivacyCollectedDataTypeTracking</key>
    <false/>
    <key>NSPrivacyCollectedDataTypePurposes</key>
    <array>
        <string>NSPrivacyCollectedDataTypePurposeAnalytics</string>
    </array>
</dict>
```

In App Store Connect answer Device ID → Analytics, not linked to the user's identity, not used for tracking.

### macOS Cohort apps: declare UserDefaults access

The macOS Cohort identifier is stored in an app-scoped UserDefaults suite. Because this API is only used in macOS Cohort mode, the SDK does not bundle its required-reason declaration. Add this entry to your **app's** `PrivacyInfo.xcprivacy` under `NSPrivacyAccessedAPITypes`:

```xml
<dict>
    <key>NSPrivacyAccessedAPIType</key>
    <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
    <key>NSPrivacyAccessedAPITypeReasons</key>
    <array>
        <string>CA92.1</string>
    </array>
</dict>
```

If the app calls `setUserIdentifier(_:)`, the answer changes: the hashed app-supplied identifier is a **User ID**. Whether it counts as linked to the user is the app's decision with counsel; update the manifest and the App Store answers to match.

Opting into automatic version events (`app.firstLaunchOfVersion` and `app.update`) works in both Cohort and Zero-ID modes when the host app explicitly enables them and supplies a read-only `VersionStore` — the host owns persistence (the SDK never writes it, never stores a second Keychain item, and sends no wire identifiers in Zero-ID mode). Without a host-supplied `VersionStore`, Zero-ID never emits `app.firstLaunchOfVersion` or `app.update`. Only the coarse previous `major.minor` leaves the store as the update parameter. The host is responsible for updating the store across launches and for any ePrivacy/storage disclosure of its own state.

The consent gate is gone. The collection kill switch is the per-app `preConsentCollection` option: `.anonymous` (default) sends normally; `.none` sends nothing until the app explicitly enables collection via `PeriscopIQ.enableCollection()`. The durable switch is host-owned — the SDK never persists it. Opt-out (`PeriscopIQ.optOut()`) stops all sending; the host owns the durable preference.

Review the app's manifest and App Store answers with counsel, including any required-reason APIs used by host-owned persistence.

## Draft store disclosures (pending legal review)

These snippets are drafts pending legal review; verify them against your app's complete data flows.

- **Apple:** Product Interaction (and Diagnostics when you enable diagnostics) — **Not Linked to You**, **Not used for tracking**. Never answer "Data Not Collected".
- **Google Play Data safety:** App interactions (and diagnostics when enabled) — collected, not shared, no identifiers in Zero-ID. Never answer "Data Not Collected".

## Manual validation

Archive a sample app that integrates the package, open the archive and choose Generate Privacy Report in Xcode. Confirm the SDK manifest is included and the combined report matches the tables above. This step is manual and has not been run in CI.

## Platform verification

Device-local storage (Keychain deletion, UserDefaults suite, IDFV) is specific to Apple. Verify the actual behavior with the signed app on the platforms you ship. The Linux build exercises the lifecycle through injected seams and the dependency-free SHA-256.
