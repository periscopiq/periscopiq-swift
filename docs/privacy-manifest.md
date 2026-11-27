# Privacy manifest — Zero-ID and Cohort

The Swift SDK ships a bundled `PrivacyInfo.xcprivacy` (see
[the resource](../Sources/PeriscopIQ/PrivacyInfo.xcprivacy)). This document
describes what that manifest declares, how to verify it, and what Cohort mode
would need before the app enables it.

## Zero-ID (default)

The manifest declares:

- `NSPrivacyTracking` — `false`
- `NSPrivacyTrackingDomains` — empty
- `NSPrivacyCollectedDataTypes` — empty
- `NSPrivacyAccessedAPITypes` — empty

Zero-ID events are sent to the ingest endpoint, but the SDK itself stores
nothing and reads nothing: no identifiers of any kind, no files, no
defaults, no secure storage (Keychain-like), no required-reason APIs. The
repository-level source check (`scripts/check-zero-id-apis.sh`) enforces this
over `Sources/` in CI.

The manifest declares the SDK's own posture. The privacy manifest for the
**app** is the app's responsibility — the SDK ships this file as a package
resource so the app can merge it into its own bundle and satisfy Apple's
privacy-lint at build time.

## Manual owner step — Xcode Privacy Report

The Xcode Privacy Report is a human check; it is **not** automated by CI.
Per release, before App Store submission:

1. Open the sample app (with repository access) and confirm the package was
   added by URL and that the app builds.
2. Build the app and open the Privacy Report for the build (Xcode's built-in
   privacy manifest linting reports missing or invalid manifests in the
   build phase / build log).
3. Confirm the manifest is detected, that no required-reason API is flagged
   as undeclared, and that the manifest's tracking and data-type sections
   match the Zero-ID claims in this document.
4. Record the verification in the app release notes. Sign off Cohort mode
   changes against this document before enabling them.

This step is intentionally manual: a correct package-level manifest does not
guarantee a correct app-level one.

## Cohort mode (#117 — not yet enabled)

Cohort mode (`cohort`) is reserved for issue #117 and is **not** accepted by
the SDK today — configuration with `privacyMode: .cohort` is rejected.
Before Cohort mode may be enabled for an app, the app must:

- **On-device seed (install value).** The SDK generates a 16-random-byte
  install value rendered as 32 lowercase hex characters and stores it
  on-device (via the host's own persistence — Keychain/secure preferences —
  not the SDK). The install value is never transmitted; the client derives
  `cohortHash = SHA-256(utf8(installValue + appId))` per the privacy spec
  §3.1–3.2.
- **Consent / lawful-basis caveat.** Cohort storage goes beyond what is
  strictly necessary, so the app's privacy policy must describe the
  install-value storage and its purpose, and a lawful basis (legitimate
  interest or consent) must be documented before Cohort mode is enabled
  (privacy spec §6.4). This is **proposed, pending legal sign-off** — do not
  enable Cohort mode for an app before counsel approves the privacy
  metadata for it.
- **Privacy manifest.** The app's manifest must then declare the collected
  data type for the install value (and the cohort hash derived from it)
  with the purposes the app documents, plus any accessed APIs the hosting
  storage uses. The package's own manifest is unchanged in Zero-ID mode;
  a Cohort-mode app plan includes a manifest update with counsel's
  guidance.
- **Deletion path.** An app-level delete/reset control plus the SDK's
  `optOut` must be offered (privacy spec §6.4).

## Platform notes

Apple-only behavior (receipt checks, notification-center hooks) lives behind
`canImport`/`os` guards; the core builds and tests on Linux. On Linux the
default environment is `.production` (the wire-schema `env` tag comes from
the explicit `environment` option or the configured default), and preview
suppression has no effect.
