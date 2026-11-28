# Diagnostics

Every diagnostics feature is off by default. Enable only the collectors needed
by the app:

```swift
var options = Options()
options.diagnostics.launchTime = true
options.diagnostics.mainThreadHangs = true
options.diagnostics.metricKit = true
options.diagnostics.durations = true
options.diagnostics.errors = true
```

Use `PeriscopIQ.measure(operation:)` for a bounded operation name. The SDK
records a fixed duration bucket rather than the raw timing. Use
``PeriscopIQ/error(_:)`` for redacted errors: only domain, type name, code, and
timestamp are reported. Descriptions, user info, paths, and stack traces are
never added.

See the repository's `docs/diagnostics.md` for the bucket vocabulary, server
configuration requirement, and measurement overhead budget.
