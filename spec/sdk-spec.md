# Cross-SDK Protocol and Behavior Specification

**Status:** Draft
**Version:** 1.0
**Last updated:** 2026-11-27

Every PeriscopIQ SDK (TypeScript/JavaScript, Swift/SwiftUI, and the planned others) MUST behave
identically: the same wire format, the same batching, the same retry and privacy behavior. This
document is the normative behavioral contract. Any SDK that diverges from it is non-conformant;
any divergence is a bug.

## 1. Public API shape

Every SDK MUST expose the following surface. The wire format and limits are defined by the
wire schema (`batch.v1`, `v: 1`) in `packages/schemas`; the privacy-mode values are `zero_id`
(wire) / `zeroId` (TypeScript, `.zeroId` in Swift) and `cohort` (unchanged in all SDKs).

### 1.1 Public methods

| Method                         | Description                                                                                        |
| ------------------------------ | -------------------------------------------------------------------------------------------------- |
| `configure(options)`           | Configure the SDK for an app. Called once at app start (or at most once per app-id lifetime).      |
| `view(name, options?)`         | Send a `view` event.                                                                               |
| `feature(name, options?)`      | Send a `feature` event.                                                                            |
| `event(name, options?)`        | Send a generic `event`.                                                                            |
| `value(name, value, options?)` | Send a `value` event carrying a numeric `value` (and optional `unit`).                             |
| `info(name, value, options?)`  | Send an `info` event (configuration-state count).                                                  |
| `transition(flow, from, to, options?)` | Send an aggregate-only stage→stage edge inside one named flow.                                |
| `flush()`                      | Flush any buffered events immediately (idempotent).                                                |
| `optOut()`                     | Permanently stop sending events (app-level opt-out — the app persists the choice).                 |
| `optIn()`                      | Re-enable sending after an opt-out.                                                                |
| `setUserIdentifier()`          | Optional cross-device cohort identifier source (Cohort mode; nil reverts to the platform default). |

### 1.2 `configure` options

| Option                 | Type                                                                                         | Default                        | Required |
| ---------------------- | -------------------------------------------------------------------------------------------- | ------------------------------ | -------- |
| `appId`                | `app_` + 8–64 chars (`^app_[A-Za-z0-9_-]{8,64}$`)                                            | —                              | Yes      |
| `privacyMode`          | `zero_id` \| `cohort`                                                                        | `zero_id`                      | No       |
| `endpoint`             | `https://<ingest-origin>/v1/ingest`                                                          | derived from app's environment | No       |
| `environment`          | `production` \| `testflight` \| `debug`                                                      | `production`                   | No       |
| `batchSize`            | integer, 1–100                                                                               | 25 events                      | No       |
| `flushIntervalSeconds` | integer, 1–600                                                                               | 30                             | No       |
| `debug`                | boolean                                                                                      | `false`                        | No       |
| `testMode`             | boolean \| null                                                                             | automatic from build (`true` in DEBUG, `false` otherwise) | No |
| `automaticEvents`      | partial map of `launch` / `foreground` / `firstLaunchOfVersion` / `update` booleans (see §4) | see §4                         | No       |
| `preConsentCollection` | `.anonymous` \| `.none`                                                                      | `.anonymous`                   | No       |
| `clientSalt`           | string (≤ 64 chars; empty by default) — client-side salt mixed into the cohort hash          | `""`                           | No       |

`privacyMode` defaults to `zero_id` for every new app (per `docs/privacy/spec.md` §1). Opting into
Cohort mode MUST be granted and recorded server-side ([#31](#31)); the SDK MUST NOT switch an app
into Cohort mode on its own. A `configure` call with a mode the server has not approved for the
app is rejected by the ingest worker.

### 1.3 Naming rules and parameter limits

Everything the SDK accepts at the API boundary MUST conform to the wire-schema limits. The
schema constants in `packages/schemas` are authoritative:

- Event name: `^[a-z][a-z0-9_.]{0,63}$` — lowercase Latin letters, digits, underscores and
  periods, at most 64 characters (`NAME_REGEX`).
- Event count: at most 100 events per batch (`MAX_EVENTS_PER_BATCH`). The per-key quota
  bucket admits exactly one maximal batch per burst window (100 events).
- Batch size: at most 64 KiB of UTF-8 JSON per batch (`MAX_BATCH_BYTES`).
- Params: at most 10 per event (`MAX_PARAMS_PER_EVENT`); key ≤ 32 characters
  (`MAX_PARAM_KEY_LENGTH`); string value ≤ 100 characters (`MAX_PARAM_VALUE_LENGTH`);
  number/boolean values (finite numbers only). Numbers follow the ingest field policy
  ([`E_PARAM_VALUE`](../ingest/api.md#e_param_value)): integers below 2^24 (16,777,216) and
  non-integer floats with |v| ≤ 1e12. Larger integers look like identifiers (phone numbers,
  IPv4-as-integer) and are rejected.
- **Number conventions:** send durations in **seconds** (unit `s`; integers cover up to
  ~194 days, fractions such as `0.25` give sub-second precision), not milliseconds, which pass
  2^24 after ~4.6 h. Send sizes in `kb` or `mb`, and money in minor units only when it stays
  below 2^24 (otherwise major units with fractions). The SDK SHOULD apply the same check and
  drop the param or event with a debug diagnostic rather than send it.
- `value` events: numeric `value` required (same number policy); optional `unit` token
  `^[a-z][a-z0-9_]{0,15}$` (≤ 16 characters, e.g. `s`, `kb`, `usd`, `item`).
- `ts`: unix seconds (integer ≥ 0); a multiple of 60 in `zero_id` mode.
- Context (`platform`, `osMajor`, `deviceClass`, `appVersion`, `locale`) MUST be supplied by the
  SDK per the platform it runs on; the SDK MUST NOT fabricate or guess these.
- Any object or field not listed in the field table MUST be rejected at `configure` / API-call
  time (no silently-dropped unknown keys).

If a caller passes an event that does **not** satisfy these rules, the SDK MUST drop it and
surface a diagnostic in debug mode. It MUST NOT send the malformed event.

### 1.4 Method signatures (conceptual)

```
configure({ appId, privacyMode = 'zero_id', endpoint, environment, batchSize = 25,
            flushIntervalSeconds = 30, debug = false })
view(name, { ts?, params? }?)
feature(name, { ts?, params? }?)
event(name, { ts?, params? }?)
value(name, value, { ts?, params?, unit? }?)
info(name, value, { ts? }?)
transition(flow, from, to, { ts?, stepIndex?, params? }?)
flush(): Promise<void>
optOut(): void   // stops sending; the app (not the SDK) persists the preference
optIn(): void    // re-enables sending after an opt-out
setUserIdentifier(_: String?)  // cross-device identity (Cohort mode only); nil reverts to the platform default
```

`ts` defaults to the current time; in `zero_id` mode the SDK MUST quantize it to a multiple of
60 seconds before sending (or reject the event if an explicit `ts` would not be coarse).

`view`/`feature`/`event`/`value`/`info`/`transition` return synchronously; delivery is asynchronous.

## 2. Session tracking (#175)

The SDK maintains **one volatile session at a time** per app instance. A session is started and
ended entirely in memory — nothing about a session is ever persisted anywhere. Sessions are
aggregate-only: the ingest worker derives daily session rollups (`rollup_sessions_daily`,
`rollup_sessions_features_daily`) and **nothing per-session is stored**.

### 2.1 Lifecycle

| Trigger                                                  | Action                                                 |
| -------------------------------------------------------- | ------------------------------------------------------ |
| App reaches the foreground (or the page becomes visible) | End the in-flight session (if any) and start a new one |
| No activity for 5 minutes                                | End the session                                        |
| App backgrounds (or the page hides)                      | End the session immediately                            |

At the end of a session the SDK MUST emit **exactly one** `session` event into the normal batch
buffer (it is flushed by the usual triggers, §5). "Activity" means any
`view(...)` / `feature(...)` / `event(...)` / `value(...)` call. A session has no start/end
timestamps of its own — no `sessionId`, no sequence number, no raw duration or view count, no
`name`, no `params`.

A relaunch starts a fresh session; a session that never reaches a clean end (crash, force-quit)
is dropped with the volatile memory, like any buffered event.

### 2.2 The session event

```
{ "type": "session", "ts": <unix seconds>,
  "durationBucket": <one of DURATION_BUCKET_VALUES>,
  "viewsBucket": <one of VIEWS_BUCKET_VALUES>,
  "features": [<feature name, the event-name grammar>, ...],  // optional
  "cohortHash": "<64 lowercase hex>" }  // cohort mode — required by ingest
```

- `durationBucket` — the session's bucketed duration (seconds): `lt10s` (< 10s), `10-30s`
  (10–29s), `30s-1m` (30–59s), `1-3m` (1–2 min), `3-10m` (3–9 min), `10-30m` (10–29 min),
  `30m+` (30 min and up). The SDK pins the raw duration to one of these edges; the server stores
  the bucket name verbatim and never derives a raw duration.
- `viewsBucket` — the session's bucketed view count: `0` (0 views), `1` (1 view), `2-3`
  (2–3 views), `4-6` (4–6 views), `7-10` (7–10 views), `11-20` (11–20 views), `21+` (21+ views).
  The SDK pins the count to one of these buckets the same way.
- `features` — a deduplicated list of the feature-event names used during the session
  (same grammar as any event name), capped at **20** distinct names. The SDK dedupes by name and
  caps at 20 — any further names are dropped. The server re-deduplicates and re-caps
  defensively before storing the daily rollups.
- `ts` — a unix-seconds timestamp of the session end, a multiple of 60 in `zero_id` mode
  (like every other event).
- **No session identifier, no sequence number** — `sessionId` / `session_id` / `sessionID` /
  `sid` / `session_identifier` and `sessionSeq` are all rejected (`E_SESSION_ID_FIELD` /
  `E_SESSION_SEQ`). The wire schema (`packages/schemas`, `batch.v1`) is closed — any other field
  is rejected at ingest.
- **Zero-ID mode** — the SDK MUST NOT send a `cohortHash`. Sessions are Zero-ID-safe aggregate
  rows (like every other Zero-ID rollup): no identifiers, no per-session records.
- **Cohort mode** — the SDK MUST send the `cohortHash` (same vocabulary as the other cohort
  events). Session events never produce a per-event cohort record and the server never derives a
  salted hash for them — they feed the daily session rollups only.

**Swift SDK note.** The contract above ships with the Swift SDK (#114/#115) — nothing in the
current SDK emits `session` events, so no rollup rows appear until then. The Swift-side
disk-persistence test for session tracking is #116 (it extends the existing no-disk guarantee).

### 2.3 Privacy guarantees

- The SDK MUST NOT persist session state — a start/end time, a raw duration, a raw view count,
  a feature list or a session id — to any durable store, and MUST NOT log it, in any form.
- Session state lives only in volatile, in-memory process state.
- Both modes emit the same session event shape; only the presence of `cohortHash` differs.

## 3. Info events (#176)

Configuration-state counts: one `info` event per (name, value) per session is sent by the SDK,
once per session per name (deduplicated in memory only). An info event carries **no** value-level
detail beyond the short enum token (or boolean) the wire schema accepts — it is the server-side
aggregate that turns repeated sends into daily counts.

### 3.1 The info event

```
{ "type": "info", "name": "<event-name grammar>",
  "value": <boolean | "<short enum token>">,
  "ts": <unix seconds>,  "cohortHash": "<64 lowercase hex>" }  // cohort mode only
```

- `name` — the event-name grammar: `^[a-z][a-z0-9_.]{0,63}$` (`NAME_REGEX`).
- `value` — a **boolean** (`true`/`false`) or a short enum token matching
  `^[a-z0-9][a-z0-9_.-]{0,31}$` (`INFO_VALUE_REGEX`) — at most 32 characters, no free text.
  Anything else is rejected with the reason code `E_INFO_VALUE`.
- `ts` — unix seconds, a multiple of 60 in `zero_id` mode (like every other event).
- **No identifier fields** — `sessionId` / `session_id` / `sessionID` / `sid` / `session_identifier`
  and `sessionSeq` are rejected (`E_SESSION_ID_FIELD` / `E_SESSION_SEQ`). The wire schema is
  closed — any other field is rejected at ingest.
- **Zero-ID mode** — the SDK MUST NOT send a `cohortHash`. Info events are Zero-ID-safe
  aggregate rows (like every other Zero-ID rollup): daily counts per (name, value) in
  `rollup_info_daily`, never per-event records.
- **Cohort mode** — the SDK MUST send the `cohortHash` (same vocabulary as the other cohort
  events). Info events still aggregate-only — no per-event salted hash, no per-event record.

### 3.2 Dedup contract

The SDK MUST send at most **one** `info` event per session per name. In-memory dedup is the SDK's
job: the server counts every accepted event as sent (repeated identical info events in one
batch are counted per event, not deduplicated). Across sessions, repeated identical info events
are also counted as sent — the server never dedupes across sends.

### 3.3 M2 hook (#28 / #33)

Closed-schema allowed values (#28) and small-count thresholds (#33) are M2 — the server enforces
them at write time when they land; until then, every accepted info event is counted.

## 3.4 Transition events (#257)

Aggregate-only stage→stage edges inside one named flow (`gameplay`, `onboarding`, `store`):

```
{ "type": "transition", "flow": "<flow grammar>", "from": "<stage grammar>",
  "to": "<stage grammar>", "stepIndex": <1..20, optional>,
  "params": { "<low-cardinality key>": <value>, ... },  // at most 2, optional
  "ts": <unix seconds>, "cohortHash": "<64 lowercase hex>" }  // cohort mode only
```

- `flow` — 1–48 characters matching `^[a-z][a-z0-9_-]{0,47}$`.
- `from` / `to` — 1–64 characters matching `^[a-z][a-z0-9_.]{0,63}$` (the stage-name grammar).
- `stepIndex` — optional, an integer 1 through 20.
- `params` — optional, at most 2 entries; keys match `^[A-Za-z][A-Za-z0-9_.-]{0,31}$` and are
  trimmed (no leading/trailing whitespace); values are strings of at most 100 UTF-16 code units,
  finite numbers (integers below 2^24, non-integer floats with |v| ≤ 1e12) or booleans.
- `ts` — unix seconds, a multiple of 60 in `zero_id` mode (like every other event).
- **Aggregate-only** — a transition carries no `name`, no `sessionSeq`, and never a cohort hash
  in `zero_id` mode. In Cohort mode the SDK MUST send the derived `cohortHash` (the same derivation
  used for the other event types). Transient single-edge timelines are never stored.
- Identifier heuristics are applied to `flow`, `from`, `to`, and `params` — identifier-like
  values are rejected (`E_PII_REJECTED`).
- Any malformed input is dropped with a fixed diagnostic, never sent. Transitions are not
  activity: they never create, end, or extend a session.

## 4. Automatic app lifecycle events (#177)

The SDK emits four **automatic** lifecycle events — the app never calls them and no custom
event may use their names. Every one is a `type: "event"` wire event whose `name` is reserved in
the `app.*` namespace (any other `app.*` name — or any documented name on any other event type —
is rejected with `E_RESERVED_NAME`):

| Event                     | Wire name                  | Params                                                               | Emitted when                                                 | Default |
| ------------------------- | -------------------------- | -------------------------------------------------------------------- | ------------------------------------------------------------ | ------- |
| App launch (cold or warm) | `app.launch`               | `launch`: `"cold"` or `"warm"` (required)                            | once per app launch                                          | on      |
| Foreground                | `app.foreground`           | none                                                                 | each time the app reaches the foreground                     | on      |
| First launch of a version | `app.firstLaunchOfVersion` | none                                                                 | the first launch of the current app version                  | off†    |
| App update                | `app.update`               | `fromVersion`: coarse `"major.minor"` bucket (e.g. `2.3`) (required) | each launch whose version differs from the last-seen version | off†    |

† Zero-ID SDKs perform zero durable storage (docs/privacy/spec.md §2.1 / #116) and never emit
`app.firstLaunchOfVersion` or `app.update` on their own. They only emit them when the host app
explicitly opts in and supplies a read-only `VersionStore` (reusing host-owned version state;
zero SDK storage, zero wire identifiers, host is responsible for any ePrivacy/storage disclosure
of its own state).

Each event is **individually disableable** through `configure` — the `automaticEvents` option,
a partial map of the four event keys (`launch`, `foreground`, `firstLaunchOfVersion`,
`update`; omitted keys default as documented in the table). An event that is disabled — or that
the SDK cannot detect (Zero-ID without a host `VersionStore` for the version-related events) —
is simply never emitted; it is never re-emitted, rewritten or sent as anything else.

`app.launch`'s `launch` param is the SDK's own launch-state judgment (cold = process
cold-start, warm = resumed from a previous process) — the wire schema carries no other
launch state. `app.update`'s `fromVersion` is the previous version's coarse `"major.minor"`
bucket, never a raw semver — `"2.3"`, never `2.3.1-rc.1`.

**Suppression.** All four events are captured but never sent under a test harness or with
`debug: true` / a `debug` environment, exactly as every other event (§8).

**Server side.** The ingest worker accepts all four events in both privacy modes — no
mode-based rejection (see `docs/privacy/spec.md` §4d) — and they flow through the same
scrubber, debug allowance and cohort re-hash as any other `event`-type event, feeding the
normal daily event counts. No per-event rollup table exists for them.

## 5. Buffering and flush triggers

| Trigger                       | Action                                                                                                                                                                                                                           |
| ----------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Interval elapsed              | `flush()` after `flushIntervalSeconds` (default 30s)                                                                                                                                                                             |
| Buffer count reached          | `flush()` when the pending buffer reaches `batchSize` events                                                                                                                                                                     |
| App backgrounding / page hide | `flush()` (`background` event / `visibilitychange`), bounded by the maximum send deadline (any outstanding `flush()` MUST complete or be cancelled before the process exits; on failure the events are dropped, never persisted) |
| `flush()` called explicitly   | `flush()`                                                                                                                                                                                                                        |

The SDK holds events **only in volatile memory** (in Zero-ID mode, events are never persisted in
any form). Buffering is in-memory; a submitted batch may be held briefly in a bounded internal
queue for retries (§6).

Each flush assigns a fresh random UUID as its `Idempotency-Key` request header. The SDK keeps
that key with the in-memory flush and reuses it for every HTTP retry of those same events; a
later independent flush gets a new key even when its JSON body is identical. The key is discarded
when the flush is acknowledged or dropped and is never persisted.

## 6. Retry, backoff and bounded queue

After a failed or rejected send, the SDK MUST retry following exponential backoff with full jitter:

- Initial delay: 500 ms. Each retry waits `min(500 ms * 2^n, 30 s)` with ±50% jitter (full-jitter:
  a uniform random value in `[0, delay_n]`).
- Maximum attempts per batch: 5.
- After the last allowed attempt the batch is dropped (and counted/surfaced in debug logs);
  events are never persisted (Zero-ID) or retried past the limit.

Bounded queue: at most 10 unsent batches are held in memory at any time. When the queue is full,
the **oldest batch is dropped** (drop-oldest). Drops are internal and invisible to the app; the
SDK MUST NOT throw or block callers.

## 7. Response handling

| Status                  | Meaning                                                      | SDK behavior                                                                                                                                                                                                                                |
| ----------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `202 Accepted`          | Batch received, acknowledged                                 | Drop the in-flight batch; clear its buffer slot; resume flushing. No retry.                                                                                                                                                                 |
| `400 Bad Request`       | Batch malformed (schema violation, oversized, unknown field) | Drop the batch; do NOT retry; surface the error in debug logs. The SDK MUST NOT log the raw body to user-facing surfaces.                                                                                                                   |
| `401 Unauthorized`      | Invalid ingest key                                           | Do NOT retry. Stop sending permanently for this app instance; surface the error; an app owner MUST rotate the key.                                                                                                                          |
| `408 Request Timeout`   | Transient request timeout | Retry the batch per §6 with exponential backoff + jitter; drop it after the last allowed attempt. |
| `409 Conflict`          | Idempotency-key conflict | Drop; do NOT retry with that key. |
| `413 Payload Too Large` | Batch exceeds limits | Split the failed batch and pending events into smaller batches, reducing the effective batch size by 50% (bounded at 1); retry the smaller chunks. If one event still receives 413, drop only that event and continue. |
| `429 Too Many Requests` | Rate-limited | Stop sending for the `Retry-After` duration (seconds or HTTP-date, capped at 24 hours). If no header is present, stop for the full backoff interval. After the window, resume; do NOT retry a 429'd batch inside it. |
| `5xx`                   | Transient server error                                       | Retry the batch per §6 with exponential backoff + jitter; drop the batch after the last allowed attempt.                                                                                                                                    |

**Behavior when capped.** When the app is capped by quota or rate limiting, the SDK MUST stop
sending until the `Retry-After` window expires (or the next period if none is provided). Dropped
batches are not re-created, persisted, or replayed on next launch.

## 8. Opt-out, debug and environment contract

- `optOut()` MUST stop all sends in-process and discard any buffered events. The SDK does NOT
  persist the opt-out preference — **the app does** (e.g. UserDefaults / SharedPreferences); the SDK
  reads it from the app's own storage on launch. The SDK may surface the state in-process only.
- `optIn()` MUST clear the app-level preference (the app owns that) and resume normal operation.
- **Per-app `preConsentCollection`** — an optional, per-app config option repurposed as an optional
  strict "send nothing" mode: `.anonymous` (**default**: normal sending) | `.none` (the SDK sends
  nothing until the app explicitly enables collection; the app persists that switch, not the SDK).
  `.none` exists for strict jurisdictions — it is not a consent mechanism, it is a kill switch.
- The durable SDK state in Cohort mode is the cohort identifier source (see `docs/privacy/spec.md`
  §3.1) plus whatever the app persists (opt-out, `preConsentCollection`). The identifier source is
  never transmitted — only its hash (§9).
- Capture-only suppression: events MUST be captured but never sent when the SDK is configured
  with `debug: true`, or when running under XCTest or a SwiftUI preview. No network call is made
  in those cases. An explicit app opt-out also always prevents delivery.
- Test mode: `testMode: nil` resolves to `true` in DEBUG builds and `false` otherwise; an explicit
  `true` or `false` overrides that default. When enabled, the batch envelope carries `"test": true`;
  otherwise `test` is omitted. This marker is independent of `env`. Release builds, including
  simulator and TestFlight builds, are not test traffic unless the app sets `testMode: true`.
- Debug environments are sent normally and are not capture-only. DEBUG builds default to the
  detected `debug` environment and send batches marked as test.
- Environment detection: the SDK MUST detect the app's environment from `configure()` and MUST NOT
  use or infer it from device or network signals.
- App backgrounding: `flush()` MUST be triggered on app-backgrounds/page-hide, and the SDK MUST NOT
  lose events to process termination — it MUST complete or drop the flush before the process exits.

## 9. Cohort identifier derivation

Cohort mode derivation is pinned by the privacy spec (`docs/privacy/spec.md` §3.1–3.4) and
`packages/privacy` (`deriveCohortHash`, `hashCohortWithSalt`). The exact recipe:

```
identifier (platform source — §3.1) never leaves the device
clientSalt (optional app-supplied salt string, default empty) never leaves the device
cohortHash  = hex(SHA-256(utf8(identifier + clientSalt)))       // 64 lowercase hex
saltedHash  = hex(HMAC-SHA-256(key = utf8(per-app secret), message = utf8(cohortHash + appId)))
              truncated to 32 lowercase hex characters (128 bits)
```

`setUserIdentifier(_:)` supplies a cross-device identity; `nil` reverts to the platform default.
`setUserIdentifier` + the identifier source are available in Cohort mode only — Zero-ID must never
read or create either.

**Test vectors** (computed with the production implementation in `packages/privacy`; pinned by a
vitest test in the same package — do not change the algorithm or the vectors without bumping the
wire schema).

| identifier                          | clientSalt | appId                              | cohortHash (64 hex)                                                | saltedHash (per-app secret = `test-server-secret-2026-11-27`) |
| ----------------------------------- | ---------- | ---------------------------------- | ------------------------------------------------------------------ | ------------------------------------------------------------- |
| `000102030405060708090a0b0c0d0e0f`  | `""`       | `app_test000000000000000000000000` | `d65df89f702eec58ca3c7bf2001c9ffc7cd80553ae01d42a799ba26756142d96` | `db31138959ea24071791cadd98b73cd0`                            |
| `f7c0a12345e8c8ba3dd786c074db5f2a`  | `""`       | `app_web000000000000000000000001`  | `c7e7c55ab3b94e2ba2a234c9439f9d21377aec16d1f404d07ad78174b643f755` | `6d6ed99bbe2a6320b2ba8ff411bac853`                            |
| `112233445566778899aabbccddee0011`  | `""`       | `app_beta000000000000000000000002` | `200a8831031f20d52268aa4149b845c2036b23475eb709ea6abd2c332924ea05` | `29c72795f6a7ebfd9aa6d0ad895293a7`                            |
| `5f3c2a1b4d8e0f6a9c2b5d7e8f0a1b2c3` | `e2c9f1a9` | `app_web000000000000000000000001`  | `d51d5c53540c1bcfabc1d87cac6ab400e897823027fc7a9e1c4fa74755e78207` | `5e80ceffe42af9473a9113d73a075554`                            |

## 10. An SDK MUST NEVER

- persist events to disk, localStorage, IndexedDB, files, or any other durable store
- read advertising identifiers (IDFA / GAID) or any other identifier of any kind — neither to send nor to store
- set cookies
- read device identifiers (UDID, IMEI, MAC, Android ID, etc.)
- use fingerprinting — including device-class or OS-level fingerprinting to disambiguate users
- send IP-derived data (region, location, network details) — regions come from the edge, not from device data
- switch privacy modes on its own (Cohort mode is server-approved per app)
- retry a batch past the maximum attempt count or silently rewrite a rejected event

## 11. References

- Privacy spec: `docs/privacy/spec.md` (mode semantics, field table, guarantees)
- Glossary: `docs/concepts/glossary.md` (ingest key, rollup, per-app secret)
- Wire schema: `packages/schemas` (`batch.v1`)
