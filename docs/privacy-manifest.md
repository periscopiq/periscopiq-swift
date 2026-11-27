# Apple privacy manifest guidance

## Zero-ID

The package ships `PrivacyInfo.xcprivacy` as a SwiftPM resource. It declares no tracking, no tracking domains, no collected data types, and no required-reason API access. The SDK keeps events and session state in memory. If the app supplies an opt-out preference at configuration (`options.optOutPreference`) or a version-store hook, the app controls its own persistence and declarations. The SDK never persists the opt-out preference or a version item itself.

For an app that integrates the package, generate Xcode’s Privacy Report from an archive and confirm the SDK manifest is included and the combined report reflects the app’s data collection and APIs.

## Cohort

Cohort requires server approval for the app. The SDK stores an app-scoped install value in Apple’s device-local data protection Keychain once consent is active and an event needs delivery. The 16 random bytes are encoded as 32 lowercase hex characters. The raw value stays on-device. Each Cohort event carries the lowercase SHA-256 hex digest of the UTF-8 install value followed by the PeriscopIQ app ID. The server re-hashes it with a rotating salt. Retention curves are limited to a single salt window.

Opting into automatic version events is enabled in Cohort mode only. The SDK takes the last seen app version exclusively from a read-only host-supplied `VersionStore` — the host owns persistence (the SDK never writes it, and never stores a second Keychain item). The host is responsible for updating the store across launches. Only the coarse previous `major.minor` leaves the store as the update parameter. Zero-ID never emits `app.firstLaunchOfVersion` or `app.update`, even when a host store is supplied.

Consent gating defaults to on. The app developer determines the consent flow with counsel and reapplies the choice at each launch. Consent and disclosure obligations for on-device storage, including EU and UK rules, remain subject to legal review. Document the install value, Cohort hash, server re-hash, and analytics purposes in the app’s privacy policy.

For a Cohort integration, review the app’s privacy manifest and App Store disclosures with counsel. Cover the transmitted app-scoped hash and analytics data, their purposes and linkage, and any required-reason APIs used by host-owned persistence. Generate a fresh Xcode Privacy Report for that integration and reconcile it with the app’s actual behavior.

Expose controls to withdraw Cohort consent and reset the identifier. Both are async and return a fixed, payload-free `CohortDeletionStatus`; on `.failed` the host persists the pending-deletion state (`options.pendingCohortDeletion`) and passes it back at the next configuration. Withdrawal cancels queues and deletes the SDK-managed install value. The host owns its own version store and deletion. Reset rotates the install value for subsequent events. Opt-out stops analytics delivery; the host owns the durable preference.

## Platform verification

Device-local Keychain access is specific to Apple. Verify it with the signed app on the platforms you ship. The Linux build exercises storage and lifecycle through injected seams.
