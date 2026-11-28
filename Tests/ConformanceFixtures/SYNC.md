# Conformance scenario fixture

`scenarios.json` is copied without modification from
`packages/conformance/scenarios.json` in the PeriscopIQ monorepo. The Swift
driver maps each scenario's input, scripted response, and expectation fields
to `ConformanceDriverTests`; its mock transport never contacts an ingest
service. When the shared fixture changes, sync this file and update the
checksum below from the same source revision.

`ConformanceDriverTests` maps the `input` fields to tracking calls and batch
configuration, and feeds `responses` to the in-memory `Transport` stub. Each
`expected*` field is asserted by its matching test; the payload test also uses
the SDK's batch.v1 validator. This implements the driver contract and
expectations described in `docs/sdk/conformance.md` in the monorepo. The
planted privacy-mode mutation is the protocol-violation self-test.

SHA-256 (`scenarios.json`):
`a54153d8606519d6db3bf43716a2f37918544d4d8f42f9fe1892c649372af03e`
