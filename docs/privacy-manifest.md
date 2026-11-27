# Apple privacy manifest guidance

## Zero-ID

The package ships `PrivacyInfo.xcprivacy` as a SwiftPM resource. It declares no tracking, no tracking domains, no collected data types, and no required-reason API access. The SDK keeps events and session state in memory. If the app supplies an opt-out or version-store hook, the app controls its own persistence and declarations.

For an app that integrates the package, generate Xcode’s Privacy Report from an archive and confirm the SDK manifest is included and the combined report reflects the app’s data collection and APIs.

## Cohort

Cohort requires server approval for the app. The SDK stores an app-scoped install value in Apple’s device-local data protection Keychain once consent is active and an event needs delivery. The 16 random bytes are encoded as 32 lowercase hex characters. The raw value stays on-device. Each Cohort event carries the lowercase SHA-256 hex digest of the UTF-8 install value followed by the PeriscopIQ app ID. The server re-hashes it with a rotating salt. Retention curves are limited to a single salt window.

Opting into automatic version events can also store the last seen app version locally. The SDK uses it to detect patch changes and sends only the previous `major.minor` value in the update parameter. The app can supply its own `VersionStore` instead.

Consent gating defaults to on. The app developer determines the consent flow with counsel and reapplies the choice at each launch. Consent and disclosure obligations for on-device storage, including EU and UK rules, remain subject to legal review. Document the install value, Cohort hash, server re-hash, and analytics purposes in the app’s privacy policy.

For a Cohort integration, review the app’s privacy manifest and App Store disclosures with counsel. Cover the transmitted app-scoped hash and analytics data, their purposes and linkage, and any required-reason APIs used by host-owned persistence. Generate a fresh Xcode Privacy Report for that integration and reconcile it with the app’s actual behavior.

Expose controls to withdraw Cohort consent and reset the identifier. Withdrawal cancels queues and deletes SDK-managed Cohort data. The host manages deletion for its own version store. Reset rotates the install value for subsequent events. Opt-out stops analytics delivery.

## Platform verification

Device-local Keychain access is specific to Apple. Verify it with the signed app on the platforms you ship. The Linux build exercises storage and lifecycle through injected seams.
