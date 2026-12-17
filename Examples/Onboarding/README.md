# First export, offline

Use Xcode and XcodeGen from this directory. The generated project consumes this
checkout. Both targets force Zero-ID capture only. No account or real key is required.
Set `SIMULATOR_ID` to a dedicated booted iPhone simulator's UDID.

```sh
xcodegen generate
xcodebuild -project Onboarding.xcodeproj -scheme Onboarding -destination "id=$SIMULATOR_ID" -derivedDataPath "$TMPDIR/pq-onboarding" build
xcodebuild -project Onboarding.xcodeproj -scheme OnboardingTV -destination 'generic/platform=tvOS Simulator' -derivedDataPath "$TMPDIR/pq-onboarding-tv" build
xcrun simctl install "$SIMULATOR_ID" "$TMPDIR/pq-onboarding/Build/Products/Debug-iphonesimulator/Onboarding.app"
xcrun simctl launch --console-pty "$SIMULATOR_ID" com.periscopiq.samples.onboarding --offline-smoke
```

Expect three local captures and a completion marker. Stop the console with
Control-C. Launch without `--offline-smoke` to try the controls. Both built apps
must include `PeriscopIQ_PeriscopIQ.bundle/PrivacyInfo.xcprivacy`.
The simulator does not prove signed device or TestFlight behavior.

Run `PRINT_SAMPLE_BATCH=1 swift test` from the SDK root to exercise the in-memory
transport with synthetic phone and television context, deterministic environment
probes, opt-out and storage checks. Each `ONBOARDING_FIXTURE` has one
`onboarding.started`, one `tutorial.completed`, one `first_export.completed` and
one session summary. These are independent event totals. Zero-ID does not identify
a person or establish an ordered journey. No actions are persisted across launches.
