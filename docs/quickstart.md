# Swift quickstart

## Install

In Xcode, choose **File → Add Package Dependencies**, then enter:

<!-- BEGIN QUICKSTART:install -->
```text
https://github.com/periscopiq/periscopiq-swift.git
```
<!-- END QUICKSTART:install -->

Add the **PeriscopIQ** product to your app target. Set your app's Marketing
Version (`CFBundleShortVersionString`) to a three-component version such as
`1.2.3`.

## Configure privacy mode

Use the app ID and write-only ingest key from PeriscopIQ. Zero-ID is the
default and needs no additional approval. Cohort mode requires PeriscopIQ to
enable it for your app; select `.cohort` only after that approval.

<!-- BEGIN QUICKSTART:configure -->
```swift
import PeriscopIQ

var options = Options()
options.privacyMode = .zeroId // Use .cohort only if PeriscopIQ has enabled it for your app.
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)
```
<!-- END QUICKSTART:configure -->

## Send your first event

Call the tracking API after configuration:

<!-- BEGIN QUICKSTART:first-event -->
```swift
PeriscopIQ.event("checkout.completed")
```
<!-- END QUICKSTART:first-event -->

## Verify delivery

Open the **Live Event Inspector** in the [PeriscopIQ dashboard](https://app.periscopiq.com/live-tail)
and trigger the event in your app to confirm it arrives.

Review the [Apple privacy-label guidance](privacy-manifest.md) before release.
Zero-ID and Cohort have different Device ID declarations for your app's privacy
manifest and App Store Connect answers.
