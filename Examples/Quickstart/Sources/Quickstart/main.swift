// BEGIN QUICKSTART:install
// https://github.com/periscopiq/periscopiq-swift.git
// END QUICKSTART:install

// BEGIN QUICKSTART:configure
import PeriscopIQ

var options = Options()
options.privacyMode = .zeroId // Use .cohort only if PeriscopIQ has enabled it for your app.
PeriscopIQ.configure(
    appID: "app_REPLACE_WITH_APP_ID",
    ingestKey: "REPLACE_WITH_INGEST_KEY",
    options: options
)
// END QUICKSTART:configure

// BEGIN QUICKSTART:first-event
PeriscopIQ.event("checkout.completed")
// END QUICKSTART:first-event
