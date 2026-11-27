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

| Method                         | Description                                                                                   |
| ------------------------------ | --------------------------------------------------------------------------------------------- |
| `configure(options)`           | Configure the SDK for an app. Called once at app start (or at most once per app-id lifetime). |
| `view(name, options?)`         | Send a `view` event.                                                                          |
| `feature(name, options?)`      | Send a `feature` event.                                                                       |
| `event(name, options?)`        | Send a generic `event`.                                                                       |
| `value(name, value, options?)` | Send a `value` event carrying a numeric `value` (and optional `unit`).                        |
| `info(name, value, options?)`  | Send an `info` event (configuration-state count).                                             |
| `flush()`                      | Flush any buffered events immediately (idempotent).                                           |
| `optOut()`                     | Permanently stop sending events (app-level opt-out).                                          |
| `optIn()`                      | Re-enable sending after an opt-out.                                                           |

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
| `automaticEvents`      | partial map of `launch` / `foreground` / `firstLaunchOfVersion` / `update` booleans (see §4) | see §4                         | No       |

`privacyMode` defaults to `zero_id` for every new app (per `docs/privacy/spec.md` §1). Opting into
Cohort mode MUST be granted and recorded server-side ([#31](#31)); the SDK MUST NOT switch an app
into Cohort mode on its own. A `configure` call with a mode the server has not approved for the
app is rejected by the ingest worker.

### 1.3 Naming rules and parameter limits

Everything the SDK accepts at the API boundary MUST conform to the wire-schema limits. The
schema constants in `packages/schemas` are authoritative:

- Event name: `^[a-z][a-z0-9_.]{0,63}$` — lowercase Latin letters, digits, underscores and
  periods, at most 64 characters (`NAME_REGEX`).
- Event count: at most 100 events per batch (`MAX_EVENTS_PER_BATCH`).
- Batch size: at most 64 KiB of UTF-8 JSON per batch (`MAX_BATCH_BYTES`).
- Params: at most 10 per event (`MAX_PARAMS_PER_EVENT`); key ≤ 32 characters
  (`MAX_PARAM_KEY_LENGTH`); string value ≤ 100 characters (`MAX_PARAM_VALUE_LENGTH`);
  number/boolean values (finite numbers only).
- `value` events: numeric `value` required; optional `unit` string ≤ 32 characters (`MAX_UNIT_LENGTH`).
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
flush(): Promise<void>
optOut(): void   // persists the opt-out preference; discards any buffered events
optIn(): void    // re-enables sending after an opt-out
```

`ts` defaults to the current time; in `zero_id` mode the SDK MUST quantize it to a multiple of
60 seconds before sending (or reject the event if an explicit `ts` would not be coarse).

`view`/`feature`/`event`/`value`/`info` return synchronously; delivery is asynchronous.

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

† The two version-related events require Cohort mode or the host app's own version store —
Zero-ID SDKs have neither (no durable storage, docs/privacy/spec.md §2.1 / #116) and MUST NOT send them.

Each event is **individually disableable** through `configure` — the `automaticEvents` option,
a partial map of the four event keys (`launch`, `foreground`, `firstLaunchOfVersion`,
`update`; omitted keys default as documented in the table). An event that is disabled — or that
is disabled by the mode it cannot detect (Zero-ID for the version-related events) — is simply
never emitted; it is never re-emitted, rewritten or sent as anything else.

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
| `413 Payload Too Large` | Batch exceeds limits                                         | Drop the batch; reduce the effective batch size by 50% for the remainder of the session (bounded at 1); if a batch is still rejected at minimum size, stop sending.                                                                         |
| `429 Too Many Requests` | Rate-limited                                                 | Stop sending for the duration of the `Retry-After` header (seconds; in HTTP-date form also supported). If no header is present, stop for the full backoff interval. After the window, resume. Do NOT retry a 429'd batch inside the window. |
| `5xx`                   | Transient server error                                       | Retry the batch per §6 with exponential backoff + jitter; drop the batch after the last allowed attempt.                                                                                                                                    |

**Behavior when capped.** When the app is capped by quota or rate limiting, the SDK MUST stop
sending until the `Retry-After` window expires (or the next period if none is provided). Dropped
batches are not re-created, persisted, or replayed on next launch.

## 8. Opt-out, debug and environment contract

- `optOut()` MUST stop all sends in-process, discard any buffered events, and persist the
  app-level preference in the app's standard preference store (e.g., UserDefaults / SharedPreferences).
  The preference is read at every subsequent launch. This persists only the opt-out preference. The
  Cohort install value (see `docs/privacy/spec.md` §3.1) is the only other durable SDK state — it is
  the single client-side secret, is never transmitted, and is derived from only 16 random bytes
  rendered as 32 lowercase hex characters.
- `optIn()` MUST clear that preference and resume normal operation.
- Test/debug suppression: events MUST be captured but never sent when
  (a) the SDK is configured with `debug: true` (events are kept in-memory and surfaced via debug
  logging only), or (b) the environment is `debug` (or the run is inside a test harness — e.g.
  `NODE_ENV=test` / `XCTest` / `JEST_WORKER_ID`). No network call is made in either case.
- Environment detection: the SDK MUST detect the app's environment from `configure()` and MUST NOT
  use or infer it from device or network signals.
- App backgrounding: `flush()` MUST be triggered on app-backgrounds/page-hide, and the SDK MUST NOT
  lose events to process termination — it MUST complete or drop the flush before the process exits.

## 9. Cohort identifier derivation

Cohort mode derivation is pinned by the privacy spec (`docs/privacy/spec.md` §3.1–3.4) and
`packages/privacy` (`deriveCohortInstallHash`, `hashCohortWithSalt`). The exact recipe:

```
installValue (16 random bytes, 32 lowercase hex) never leaves the device
cohortHash  = hex(SHA-256(utf8(installValue + appId)))
saltedHash  = hex(HMAC-SHA-256(key = utf8(serverSalt[period]), message = utf8(cohortHash + appId)))
              truncated to 32 lowercase hex characters (128 bits)
```

**Test vectors** (computed with the production implementation in `packages/privacy`; pinned by a
vitest test in the same package — do not change the algorithm or the vectors without bumping the
wire schema). The install value encoding is pinned at 16 random bytes rendered as 32 lowercase hex
characters.

| installValue                       | appId                              | cohortHash (64 hex)                                                | saltedHash (salt = `test-salt-2026-11-27`) |
| ---------------------------------- | ---------------------------------- | ------------------------------------------------------------------ | ------------------------------------------ |
| `000102030405060708090a0b0c0d0e0f` | `app_test000000000000000000000000` | `dc34740ee4583a37e598125639eb607413fe89ec85e123bb47e9d9f917450958` | `dddee2ee5d589a56f10eaa999a5524a3`         |
| `f7c0a12345e8c8ba3dd786c074db5f2a` | `app_web000000000000000000000001`  | `fd723947774d6bac33a2d50a88ded8433a6b02536088d6b2496070690f07e48b` | `7c7cbf15625318ef95fcf1e9b44d040b`         |
| `112233445566778899aabbccddee0011` | `app_beta000000000000000000000002` | `6512bc17e9dad557f4d555763e07650bb4eec399c705ce796de6f1541eb66f12` | `104216433479c3b0c2d5a71d85444e06`         |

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
- Glossary: `docs/concepts/glossary.md` (ingest key, rollup, salt period)
- Wire schema: `packages/schemas` (`batch.v1`)
