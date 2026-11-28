# Opt-in diagnostics

Diagnostics are individually disabled by default. To enable a collector, set
its flag before calling `configure`:

```swift
var options = Options()
options.diagnostics.durations = true
options.diagnostics.errors = true
PeriscopIQ.configure(appID: "app_...", ingestKey: "...", options: options)

let result = PeriscopIQ.measure(operation: "database.fetch") {
    loadRecords()
}
PeriscopIQ.error(error)
```

`launchTime`, `mainThreadHangs`, and `metricKit` enable launch measurement,
Apple-platform main-thread stall detection, and MetricKit hang reports
respectively. `durations` enables synchronous and asynchronous `measure`
calls; `errors` enables explicit error reports. Each switch is independent.
MetricKit and the main-thread monitor are compiled only where their Apple
frameworks are available. The app must also have `diagnostics_enabled` turned
on at the server; SDK configuration cannot enable that setting.

The SDK uses the SDK spec's fixed millisecond log-linear buckets:
`lt_1ms`, `1_2ms`, `2_4ms`, `4_8ms`, `8_16ms`, `16_32ms`, `32_64ms`,
`64_128ms`, `128_256ms`, `256_512ms`, `512_1024ms`, `1024_2048ms`,
`2048_4096ms`, `4096_8192ms`, `8192_16384ms`, `16384_32768ms`, and
`32768ms_plus`. The SDK sends only the selected bucket, never the measured
duration. Launch and hang events use `app.launch_time` and `app.hang`.
Operation names should be stable, bounded tokens and must not contain user data.

Error reports contain exactly `type`, `domain`, `name`, `code`, and `ts`.
Domain and type names must match the ingest token grammar; unsupported or
unsafe values are dropped. Numeric `NSError` codes are represented as `n`
followed by the code. Localized descriptions, `userInfo`, stack traces,
parameters, and file paths are never added to the event.

All diagnostics remain in the SDK's volatile event queue and are discarded
with it. Zero-ID does not persist them to disk, preferences, or Keychain.

## Overhead budget

The disabled `measure` path has a budget of **10 microseconds per call on
average** in the lightweight 20,000-iteration test in
`DiagnosticsTests.disabledMeasureOverheadStaysWithinDocumentedBudget`. The
test intentionally uses a generous bound to tolerate shared CI machines; it
includes the operation closure and one enabled-state read. Enabled measurement
adds a monotonic-clock read and event enqueue. Benchmark release builds on the
target app/device before enabling high-frequency instrumentation.
