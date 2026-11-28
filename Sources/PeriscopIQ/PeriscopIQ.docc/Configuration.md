# Configuration

Configure the SDK once at app startup with the app ID and write-only ingest
key. Every optional feature, including all diagnostics collectors, is
configured through ``Options``.

```swift
var options = Options()
options.diagnostics.durations = true
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)
```

The SDK defaults to Zero-ID and does not persist buffered events. See
<doc:Privacy> for the behavior of each privacy mode.
