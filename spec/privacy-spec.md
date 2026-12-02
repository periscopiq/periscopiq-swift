# Privacy Architecture Specification

**Status:** Draft — all legal positions herein are proposed pending legal review by external counsel
(owner: Spyros + external counsel). They MUST NOT be published as final store-privacy statements
until counsel signs off.
**Version:** 1.0
**Last updated:** 2026-11-27
**Owner:** Spyros (owner) + external counsel

This document defines what each privacy mode may collect, store and derive. Every product, API,
SDK, ingest worker and marketing claim depends on this definition; it is normative ("MUST", "MUST
NOT"). The wire contract is `packages/schemas` (batch envelope v1, `batch.v1`); the privacy modes
are `zero_id` (Zero-ID) and `cohort` (Anonymous Cohort).

## 1. Modes at a glance

| Mode             | Human name            | Wire value | SDK value (TS / Swift) | Default                               |
| ---------------- | --------------------- | ---------- | ---------------------- | ------------------------------------- |
| Zero-ID          | Zero-ID mode          | `zero_id`  | `zeroId` / `.zeroId`   | Yes — every new app starts in Zero-ID |
| Anonymous Cohort | Anonymous Cohort mode | `cohort`   | `cohort` / `.cohort`   | No — opt-in per app ([#31](#31))      |

The default mode for new apps is `zero_id`. Per-app mode is stored in `apps.privacy_mode` and is
enforced server-side ([#31](#31)). Client software MUST NOT switch an app into a permissive mode on
its own; a mode switch is a server-side operation applied to new batches.

## 2. Zero-ID mode (default)

### 2.1 Client storage allowed

**None.** The SDK MUST NOT persist events to disk, localStorage, IndexedDB, files, cookies,
preferences or any other durable store. All events are held in a volatile in-memory buffer only,
flushed to the ingest endpoint on the configured triggers (see `docs/sdk/spec.md`). The SDK MUST
NOT read advertising identifiers (IDFA/GAID), device identifiers, or any other identifier of any
kind — neither to send nor to store.

### 2.2 Fields accepted

Only the fields listed in the field table (§4) whose mode validity includes `zero_id`. In
particular, `events[].cohortHash` and `events[].sessionSeq` are MUST NOT appear in a `zero_id`
batch; the ingest worker rejects the batch rather than silently dropping them.

### 2.3 Server-side derivations

For every valid batch the server:

1. Normalizes environment metadata ([#26](#26)): the client-reported `platform`, `osMajor`,
   `deviceClass`, `appVersion` and `locale` are checked against the wire schema and never
   reconstructed from raw device data.
2. Buckets timestamps to minute granularity (`ts` is already required to be a multiple of 60 in
   `zero_id`) and derives the UTC day bucket from it. No raw timestamps are stored.
3. Derives `coarseRegion` from Cloudflare's `request.cf.country` at the edge (§5). Application
   code never reads an IP address ([#25](#25)).
4. Applies the structural PII scrubber ([#27](#27)) and closed schema ([#28](#28)) before
   anything is persisted. The scrubber acts per rule — reject the event, drop the parameter, or
   bucket the value to `other` — never by silently sanitizing a value into place. Rejected or dropped
   values are never logged or stored; only the rule name and a per-app count are recorded.
   Documented precision/recall on the structural corpus (`packages/privacy/src/scrub.test.ts`):
   precision ≥ 0.95, recall ≥ 0.90.

   **Embedded-identifier detection.** All identifier patterns are detected as substrings, not
   only as whole-string matches: emails, IPv4 (substring, validated octets), IPv6 (full + compressed
   forms and IPv4-mapped/compatible — validated by a small parser, not a loose `:` heuristic),
   hyphenated UUIDs and bare 32-hex UUIDs, 32+ hex tokens, 24+ base64-charset tokens, JWT-like
   tokens, URLs with a query string, 13–19-digit card-like runs with separators, phone numbers
   (7–15 digits with a phone-like separator or a leading +) and 9+ digit runs. An identifier embedded
   anywhere inside a string (an IP inside a longer label, an email in a note, a card run in a
   label) is detected exactly like a whole-string match.

   **Explicit typed field policies** (`packages/privacy/src/fields.ts`). Every persisted field
   carries an explicit, typed policy — allowed type, grammar, max length and the PII/identifier
   checks that apply: event name (wire grammar + identifier patterns), session feature names,
   info name/value (grammar + identifier patterns), param keys (letter-led name grammar, max 32
   chars, identifier-pattern checks — keys are names, not raw values), param values (string ≤ 100
   chars with no embedded identifier pattern; finite, ranged numbers — integers below 2^24
   (identifier-like 10+ digit runs and 32-bit IPv4-as-integer shapes are rejected), floats with
   |v| ≤ 1e12; booleans), the value event's `unit` (token grammar `^[a-z][a-z0-9_]{0,15}$`), every
   dims record (closed platform/device-class vocabularies, non-negative osMajor ≤ 999, semver-ish
   appVersion, BCP 47-ish locale, ISO alpha-2 coarseRegion — or the `unknown` sentinel), the
   `saltedHash` (32 lowercase hex), and `app.*` documented param values (`launch` ∈ `cold`/`warm`;
   `fromVersion` a coarse `major.minor` bucket).

   These policies are applied at the **single point before any sink write — the queue-message
   build** (`apps/ingest/src/queue-messages.ts`). A structural hit is never silently stripped: the
   event is rejected with the documented reason code ([docs/ingest/api.md](../ingest/api.md)), the
   rest of the batch continues (per-event partial-accept), and the rejection is recorded in the
   response counts and counters. A message that reaches the queue has been through this gate.

5. Aggregates events into per-day aggregate rows only (§2.4). Raw events are never stored.

### 2.4 Storage granularity

Aggregates are stored per app, per UTC day, keyed by:

```
(date, platform, osMajor, deviceClass, appVersion, locale, coarseRegion)
```

Each row carries aggregate counters only (e.g. total events, events by `type`, and per-`name`
breakdowns subject to §2.5 small-count suppression). Events themselves, `ts`, and any per-event
detail are MUST NOT be persisted. Both privacy modes write the same identifier-free
(Zero-ID-safe) aggregate rows — cohort rows carry no cohort hash, no unique counts and no
per-event detail either.

### 2.5 Retention

Daily aggregate rows (Zero-ID and Cohort alike) are retained for **400 days** (approximately 13
months), after which they are purged by the scheduled retention/purge job ([#32](#32)).
Breakdowns whose contributing event count is below the small-count threshold (§2.6) are
suppressed. Rows below the threshold MUST NOT appear in exports or public links.

## 3. Anonymous Cohort mode (opt-in per app)

Cohort mode exists to answer cohort-style questions (distinct-user DAU/WAU/MAU, retention curves,
funnels) without ever identifying or linking a person. It is strictly opt-in per app
([#31](#31)); the app owner sees exactly which questions it unlocks.

### 3.1 Client storage allowed

Client software in Cohort mode persists the app's cohort identifier source — the raw identifier
the local hash is derived from:

- **iOS, tvOS, visionOS**: `UIDevice.current.identifierForVendor` (IDFV). If IDFV is not available
  yet (before the first unlock), the SDK falls back to a fixed string derived from the platform and
  the app version — documented as not unique per user until IDFV resolves, and resolved once at
  startup.
- **watchOS**: `WKInterfaceDevice.current().identifierForVendor`, with the same fallback.
- **macOS**: a random UUID, generated once and persisted in a UserDefaults suite scoped to the app ID.
- **Linux / other**: a static string derived from the platform and the app version — documented as
  not unique per user.

An optional `setUserIdentifier(_:)` lets the app supply a cross-device identity; `nil` reverts to the
platform default. The raw identifier MUST NOT be transmitted — only the hash of it (§3.2). The
persistent client state is otherwise Zero-ID-compliant (no events, no other identifiers).

Zero-ID mode persists nothing durable (§2.1).

### 3.2 Client-side derivation (cohort hash)

On the client, for each event the SDK computes:

```
cohortHash = hex(SHA-256(utf8(identifier + clientSalt)))
```

where `identifier` is the platform-level identifier source (§3.1) and `clientSalt` is an optional
app-supplied salt string (empty by default). The output is **64 lowercase hex characters**, sent in
the event's `cohortHash` field. The client MUST NOT send the identifier or any other identifier
itself. The envelope's `appId` IS sent with every batch — it is a required wire-schema envelope
field ([#12](#12)) and is explicitly permitted; it is never used to identify a person.

### 3.3 Server-side derivation (salted re-hash)

On the server, every `cohortHash` is re-hashed with the app's **per-app secret server salt**:

```
saltedHash = hex(HMAC-SHA-256(key = utf8(per-app secret), message = utf8(cohortHash + appId)))
             truncated to 32 lowercase hex characters (128 bits)
```

The per-app secret is 32 random bytes (64 lowercase hex), generated on app creation (and on the
first cohort batch for any app missing one — see the scheduled backfill), encrypted at rest with
AES-GCM (256-bit key from the `SALT_ENCRYPTION_KEY` secret) and **stored only in the control-plane
D1** (`app_secrets`). It is never shared with, shown to or returned to the customer — no API,
dashboard, export or log ever returns it. The server stores the truncated `saltedHash`, never the
`cohortHash` and never the identifier ([#29](#29)). The `appId` is mixed into the message so that
the same client hash yields different stored values across apps. The salted hash is what powers
DAU/WAU/MAU, retention curves and funnels. Only scrubbed and re-hashed values may enter any durable
sink — see [docs/infra/services.md](../infra/services.md) §Durable-sink guarantees.

### 3.4 Per-app secret lifetime

The per-app secret is **per app** (not per org, not per period) and **stable over time** — it does
not rotate. The same secret is used for every cohort event for that app, so the stored `saltedHash`
is stable and retention cohorts / monthly active users work across periods.

The per-app secret is:

- seeded from `crypto.getRandomValues` at app creation (and lazily — by the ingest read path or
  the scheduled backfill — for any app missing one, e.g. apps created before this change);
- 32 random bytes (64 lowercase hex);
- encrypted at rest with AES-GCM (256-bit key from the `SALT_ENCRYPTION_KEY` secret), stored in the
  control-plane D1 (`app_secrets`) — never in KV, backups, logs, exports or any API response;
- destroyed on app deletion ([#34](#34)) — the app row, its keys, its counters and its per-app
  secret are all removed in the same operation, so no remaining cohort hash is linkable to the
  deleted app.

Retention of the **cohort aggregate data** (not the secret) is enforced by deleting rows — the
scheduled retention/purge job ([#32](#32)) — with retention windows per §3.6. The secret itself has
no time-based retention: it exists as long as the app exists. Rotating the secret on a schedule is
deliberately not done — it would break retention cohorts and MAU/WAU analysis; retention is
enforced by deleting the rows (M2, #32), not by rotating the secret.

### 3.5 What the stable salted hash permits

The stable per-app secret means `saltedHash` is the same value for the same underlying cohort every
day/month — cross-period analysis works by design:

- **DAU** — distinct `saltedHash` values per UTC day; current-month activity surfaces. Per-day DAU
  rows retained 31 days.
- **MAU** — distinct `saltedHash` values per UTC month; absolute retention curves and funnels
  anchored to the month that defines the window. Retained 13 months.
- **WAU** — distinct `saltedHash` values per UTC week; absolute retention curves anchored to the
  week that defines the window. Retained 26 weeks.
- **Retention curves** — computable across windows: the same stable `saltedHash` for the same
  cohort links the day/week/month rows.
- **Funnels** — stage sequences (e.g. `view` → `feature` → `event`) computed from `saltedHash`
  event sequences across windows.
- Zero-ID mode permits none of these analyses (no cohort data is stored at all).

### 3.6 Retention

Cohort aggregate rows are retained per the §3.5 windows (DAU 31 days, MAU 13 months, WAU 26 weeks)
with the retention/purge job deleting rows past the window — deletion, not salt destruction, is the
mechanism (the secret is not time-limited). Per-app deletion ([#34](#34)) erases the per-app secret,
aggregate rows and audit logs for that app within 30 days of the request with verified purge;
deleting the secret makes every remaining cohort hash unlinkable to the app.

## 4. Field table (wire schema v1 allow-list)

Every field that appears in the batch envelope v1, with type, allowed values, and the mode(s) in
which it is valid. This table MUST match `packages/schemas`' exported `ALLOWED_FIELDS` exactly
(enforced by a test in `packages/schemas`).

| Field                     | Type             | Allowed values                                                                              | Valid modes                                                                                   |
| ------------------------- | ---------------- | ------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| `v`                       | literal          | `1`                                                                                         | both                                                                                          |
| `appId`                   | string           | `^app_[A-Za-z0-9_-]{8,64}$`                                                                 | both                                                                                          |
| `env`                     | string           | `production`, `testflight`, `debug`                                                         | both                                                                                          |
| `test`                     | boolean          | optional; when emitted by the SDK, `true`                                                   | batch-level test-traffic marker; otherwise omitted                                           |
| `privacyMode`             | string           | `zero_id`, `cohort`                                                                         | both                                                                                          |
| `sdk.name`                | string           | 1–64 characters                                                                             | both                                                                                          |
| `sdk.version`             | string           | SemVer 2.0.0                                                                                | both                                                                                          |
| `context.platform`        | string           | `ios`, `android`, `web`, `macos`, `windows`, `linux`, `other`                               | both                                                                                          |
| `context.osMajor`         | integer          | ≥ 0                                                                                         | both                                                                                          |
| `context.deviceClass`     | string           | `phone`, `tablet`, `desktop`, `tv`, `watch`, `headset`                                      | both                                                                                          |
| `context.appVersion`      | string           | SemVer 2.0.0                                                                                | both                                                                                          |
| `context.locale`          | string           | BCP 47 language or language-region tag (e.g. `en`, `en-US`)                                 | both                                                                                          |
| `events[].type`           | string           | `view`, `feature`, `event`, `value`, `session`, `info`                                      | both                                                                                          |
| `events[].name`           | string           | `^[a-z][a-z0-9_.]{0,63}$` or the reserved `app.*` automatic event names (max 64 characters) | `view`/`feature`/`event`/`value`/`info` events; reserved `app.*` names only on `event` events |
| `events[].durationBucket` | string           | `lt10s`, `10-30s`, `30s-1m`, `1-3m`, `3-10m`, `10-30m`, `30m+`                              | `session` events only                                                                         |
| `events[].viewsBucket`    | string           | `0`, `1`, `2-3`, `4-6`, `7-10`, `11-20`, `21+`                                              | `session` events only                                                                         |
| `events[].features`       | array            | ≤ 20 feature names, each matching the event-name grammar (deduplicated, capped at write)    | `session` events only                                                                         |
| `events[].ts`             | integer          | unix seconds, ≥ 0; a multiple of 60 in `zero_id`                                            | both                                                                                          |
| `events[].params`         | object           | key ≤ 32 characters, ≤ 10 entries, value `string` ≤ 100 chars / finite `number` / `boolean` | both                                                                                          |
| `events[].value`          | number           | finite number                                                                               | `value` events only                                                                           |
| `events[].value` (info)   | boolean / string | boolean, or short enum token `^[a-z0-9][a-z0-9_.-]{0,31}$` (max 32 characters)              | `info` events only                                                                            |
| `events[].unit`           | string           | ≤ 16 characters, token `^[a-z][a-z0-9_]{0,15}$`                                             | `value` events only                                                                           |
| `events[].cohortHash`     | string           | 64 lowercase hex characters                                                                 | `cohort` mode only; rejected in `zero_id`                                                     |
| `events[].sessionSeq`     | integer          | ≥ 0                                                                                         | `cohort` mode only; rejected in `zero_id` and never on `session`/`info` events                |

Any field not listed in this table is MUST NOT appear in a batch — the ingest worker and the
schema validator reject unknown fields at every level ([#28](#28)).

## 4a. Environment tagging and debug data (#49)

The `env` field is a required envelope property and a rollup dimension. The allowed values are
`production`, `testflight` and `debug`; any other value is rejected at ingest (E_ENV).

- `production` — the default, queryable scope. Events are aggregated into the production rollups.
- `testflight` — TestFlight-style internal test traffic. Stored and queryable separately from
  production; never mixed into production numbers.
- `debug` — debug/development data. Debug events carry a short retention and a **separate monthly
  allowance** equal to **10% of the plan's monthly event limit** (10,000 on Free, 100,000 on
  Pro, 1,000,000 on Enterprise). Debug events never consume production quota. Events beyond the
  monthly allowance are dropped with the reason code `E_DEBUG_ALLOWANCE_EXCEEDED` and reported in
  the ingest response and the per-app rejection counters. Debug data is retained far more briefly
  than production data.

The optional batch-level `test` marker is independent of `env`. The Swift SDK emits `test: true`
for test-mode traffic and omits the field otherwise; it never emits `false`. Debug builds resolve
to test mode by default, while release and TestFlight builds (including simulator runs) do not
unless the app explicitly enables test mode.

The default query scope is `production`. Unknown `env` values are rejected at ingest (E_ENV).

### 4b. Session events and daily session rollups (#175)

A `session` event is an aggregate event — one per volatile session per app — carried by apps in
both privacy modes. It is emitted once at the end of a session (see `docs/sdk/spec.md` §2) and
carries only:

- `ts` — the session-end timestamp, a unix-seconds value (a multiple of 60 in `zero_id` mode);
- `durationBucket` — one of `lt10s` (< 10s), `10-30s` (10–29s), `30s-1m` (30–59s), `1-3m`
  (1–2 min), `3-10m` (3–9 min), `10-30m` (10–29 min), `30m+` (30 min and up);
- `viewsBucket` — one of `0` (0 views), `1` (1 view), `2-3` (2–3 views), `4-6` (4–6 views),
  `7-10` (7–10 views), `11-20` (11–20 views), `21+` (21+ views);
- `features` — a deduplicated list of at most 20 feature event names (the event-name grammar);
- `cohortHash` — cohort mode only, the same 64-hex client-side hash as any other cohort event.

It MUST NOT carry any session identifier (`sessionId` / `session_id` / `sessionID` / `sid` /
`session_identifier`), `sessionSeq`, a `name`, `params`, `value` or `unit` — every one is
rejected at ingest. No raw duration, raw view count, start/end timestamp or other per-session
detail is stored.

**Storage.** Session events feed the daily session rollup tables only: `rollup_sessions_daily`
(sessions count + duration histogram + views histogram, per UTC day, per coarse-dimension
group) and `rollup_sessions_features_daily` (per-feature sessions-per-day, same key), plus the
`rollup_sessions_batches` idempotency ledger. Both are Zero-ID-safe in both modes — they hold
bucketed counts only, never identifiers, never salted hashes, never per-session records. In
cohort mode the HTTP ingest path still enforces the cohort rules (`cohortHash` required,
per-app secret required), but no salted hash is ever derived or stored for a session event.

**Guarantees.**

- `rollup_sessions_daily` / `rollup_sessions_features_daily` / `rollup_sessions_batches` are
  registered in the explicit Zero-ID-safe set (`ZERO_ID_SAFE_TABLES` in
  `apps/api/src/cohort-purge.ts`) — a Cohort → Zero-ID switch never purges or touches them.
- Session events never enter the R2 archive or DLQ in a per-session form; the archive carries
  the daily session-rollup rows only (see `apps/ingest/src/queue-consumer.ts`).

### 4c. Info events and daily info rollups (#176)

An `info` event is an aggregate event — one per (name, value) configuration-state count — carried
by apps in both privacy modes. It is emitted at most once per session per name by the SDK
(see `docs/sdk/spec.md` §3) and carries only:

- `ts` — a unix-seconds timestamp (a multiple of 60 in `zero_id` mode);
- `name` — the event-name grammar (`^[a-z][a-z0-9_.]{0,63}$`);
- `value` — a boolean or a short enum token matching `^[a-z0-9][a-z0-9_.-]{0,31}$`
  (max 32 characters — no free text); anything else is rejected with the reason code
  `E_INFO_VALUE`;
- `cohortHash` — cohort mode only, the same 64-hex client-side hash as any other cohort event.

It MUST NOT carry `durationBucket`, `viewsBucket`, `features`, `params`, `unit`,
`sessionId` / `session_id` / `sessionID` / `sid` / `session_identifier` or `sessionSeq` — every
one is rejected at ingest. No raw value beyond the boolean/enum-token is stored.

**Dedup contract.** The SDK dedupes in memory (at most one info event per session per name); the
server counts every accepted event as sent — repeated identical info events in one batch are
counted per event, never deduplicated server-side. Redelivery of a batch is idempotent via the
per-batch ledger, so a redelivered batch does not double-count.

**PII.** The privacy scrubber applies to the info name AND the info value (booleans are
stringified before the checks) — a hit on either drops the whole event with `E_PII_REJECTED`.

**Storage.** Info events feed the daily info rollup tables only: `rollup_info_daily` (count per
(name, value) per UTC day, per coarse-dimension group) plus the `rollup_info_batches`
idempotency ledger. Both are Zero-ID-safe in both modes — they hold aggregate counts only, never
identifiers, never salted hashes, never per-event records. In cohort mode the HTTP ingest path
still enforces the cohort rules (`cohortHash` required, per-app secret required), but no salted
hash is ever derived or stored for an info event.

**Guarantees.**

- `rollup_info_daily` / `rollup_info_batches` are registered in the explicit Zero-ID-safe set
  (`ZERO_ID_SAFE_TABLES` in `apps/api/src/cohort-purge.ts`) — a Cohort → Zero-ID switch never
  purges or touches them.
- Info events never enter the R2 archive or DLQ in a per-event form; the archive carries the
  daily info-rollup rows only (`kind: "info_rollup"`, see `apps/ingest/src/queue-consumer.ts`).
- **M2 hook (#28 / #33).** Closed-schema allowed values (#28) and the small-count thresholds
  (#33, `INFO_SMALL_COUNT_THRESHOLD` in `packages/rollups/src/info.ts`) are not enforced yet —
  every accepted info event is counted as sent. The hook is documented in
  `docs/infra/rollups.md` and the PQL spec.

### 4d. App lifecycle events (#177)

`app.*` is a **reserved namespace** for the automatic SDK lifecycle events — no custom event may
use it. All four events are `type: "event"` wire events (see `docs/sdk/spec.md` §4):

| Event                     | Wire name                  | Params                                                                 | Notes                                                    |
| ------------------------- | -------------------------- | ---------------------------------------------------------------------- | -------------------------------------------------------- |
| App launch (cold or warm) | `app.launch`               | `launch`: `"cold"` or `"warm"` (required)                              | emitted once per app launch                              |
| Foreground                | `app.foreground`           | none                                                                   | emitted at each foreground transition                    |
| First launch of a version | `app.firstLaunchOfVersion` | none                                                                   | requires Cohort mode or the host app's own version store |
| App update                | `app.update`               | `fromVersion`: coarse `"major.minor"` bucket (e.g. `"2.3"`) (required) | requires Cohort mode or the host app's own version store |

Any other `app.*` name — and any documented name on any other event type — is rejected at
ingest with `E_RESERVED_NAME` (per-event-splittable). Extra or invalid params on any
documented event are rejected the same way. The events are themselves Zero-ID-safe: no
identifiers, no raw semver, no per-event detail — the params are coarse tokens only.

**Zero-ID mode.** Zero-ID SDKs have no durable storage (§2.1, #116) and never emit
`app.firstLaunchOfVersion` or `app.update` on their own. They only emit those events when the
host app explicitly opts in and supplies a read-only `VersionStore` (reusing host-owned version
state with zero SDK storage and zero wire identifiers; the host is responsible for any
ePrivacy/storage disclosure of its own state). The server accepts any of the four in both modes:
the wire schema is a closed, mode-agnostic format.

**Server side.** No mode-based rejection of the version-related events at ingest. All four
events flow through the normal event path (scrubber → debug allowance → cohort re-hash in
cohort mode) and feed the normal daily event counts — aggregate-only, never per-event
records, no per-event rollup tables.

## 5. coarseRegion

`coarseRegion` is the only geographic signal PeriscopIQ stores, and it is derived at the edge —
never from an IP address by application code.

- `locale` (client-reported, e.g. `en-US`) keeps the region subtag entirely. The client MUST NOT
  send a separate `country` field; the SDK sends only `locale`.
- `coarseRegion` is the country code from Cloudflare's `request.cf.country`, resolved by the
  privacy request wrapper in the ingest worker. Application code MUST NOT read an IP address, a
  raw request header, or any other network detail to determine a region ([#25](#25)).

**Zero-IP enforcement points ([#25](#25)).** The guarantee is enforced structurally, not by
convention:

- the ingest worker hands handlers a **sanitized request** (`@periscopiq/privacy` →
  `sanitizedRequest`) built from `sanitizedRequest()`: every IP-bearing header
  (`cf-connecting-ip`, `x-forwarded-for`, `x-real-ip`, `true-client-ip`, `forwarded`) is deleted, and
  `request.cf` is replaced by the allow-listed `cf.country` only — no city, no postal code, no ASN,
  no coordinates;
- an **ESLint rule** (`packages/config/eslint-plugins/no-ip-headers.mjs`) bans any direct access to
  those headers and to raw `request.cf` outside the wrapper (`packages/privacy/src/request-wrapper.ts`);
- logging/error paths use fixed, PII-free labels — never arbitrary param keys or values — so a
  rejected or dropped value can never carry raw PII into logs (enforced structurally by
  `@periscopiq/observability`, which accepts only allow-listed fields with primitive values and
  drops/counts everything else).

**Fallbacks:**

| Case                                                       | Value stored                                                                                  |
| ---------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| Client-reported locale region missing (e.g. `en`)          | `locale` stored as language tag only; `coarseRegion` still resolved from `request.cf.country` |
| `request.cf.country` is missing                            | `coarseRegion = "unknown"`                                                                    |
| `request.cf.country` is `XX` (unspecified)                 | `coarseRegion = "unknown"`                                                                    |
| `request.cf.country` is `T1` or any other non-country code | `coarseRegion = "unknown"`                                                                    |

**Storage:** `locale` and `coarseRegion` are stored as separate dimensions in every aggregate
row — a user in `en-GB` / a request from the US produces `locale = "en-GB"`, `coarseRegion = "US"`.
The two MUST NOT be collapsed.

**Store privacy answers:** PeriscopIQ presents region data as a coarse country-level signal. The
proposed positioning (pending legal review): "We collect a coarse country-level region derived from
network information and you may view aggregate counts by that region" — never presented as a
precise location, and never linked to an individual.

## 6. Regulatory mapping (proposed positions pending legal review)

All statements in this section are proposals; legal sign-off is pending (see §8).

### 6.1 Apple privacy nutrition label (App Store)

Zero-ID mode (proposed):

- Data Linked to You: **None**
- Data Not Linked to You: Aggregate usage statistics (events by day, platform and region)
- Purposes: App Functionality, Analytics (app performance)
- Tracking: None — no advertising identifier is used or collected

Anonymous Cohort mode (proposed):

- Data Linked to You: **None** (the cohort hash is a pseudonymous, app-scoped identifier, not linked
  to a person)
- Data Not Linked to You: Aggregate cohort statistics (DAU/WAU/MAU, retention curves, funnels)
- Purposes: App Functionality, Analytics (app performance)
- **Privacy nutrition label:** the cohort identifier → **Identifiers** section, **Device ID** or
  **User ID for Analytics** (the exact mapping is counsel's call — proposed position, not final)
- Tracking: **Not used for tracking** — the cohort hash is not an advertising identifier; counsel
  must confirm this positioning in the App Store metadata

### 6.2 Google Play Data safety (Play Console)

Zero-ID mode (proposed):

- Data collected: None that is tied to your identity (age/location/contact/identifiers/financial
  data: none)
- Collected and not linked to you: App activity (aggregate), coarse region
- Data sharing: none

Anonymous Cohort mode (proposed):

- Data collected: App activity (events per period) linked to a pseudonymous, app-scoped
  cohort identifier
- Data sharing: none
- Data deletion: app deletion within 30 days (verified purge)

### 6.3 ATT (App Tracking Transparency) position

- Zero-ID mode: **No ATT prompt required.** The SDK uses no tracking, no advertising identifier,
  and no persistent identifier of any kind — advertising tracking is out of scope entirely.
- Cohort mode: **No ATT prompt required (proposed).** The cohort hash is an app-scoped pseudonymous
  identifier used to measure product usage inside the app's own analytics — it is not an
  advertising or tracking identifier. **This is a proposed position pending legal review** and it
  MUST be confirmed by counsel before App Store metadata is published.

### 6.4 ePrivacy Art. 5(3) position

Zero-ID mode (proposed): **No storage/access on terminal equipment beyond what is strictly
necessary.** The SDK holds events in volatile memory only and stores nothing durable; it reads no
terminal-equipment state beyond what is strictly necessary to run the SDK in-memory. Under
Art. 5(3), this position does not require a separate consent or disclosure framework beyond what the
app's standard privacy policy already provides.

Anonymous Cohort mode (proposed): **The SDK stores the cohort identifier source on the terminal**
(the platform-level identifier source from §3.1 — IDFV / UUID / static string, or an optional app-
supplied cross-device identifier). That is access to terminal-equipment storage for something
beyond what is strictly necessary for the service, so:

- The app's privacy policy MUST describe the cohort identifier, the cohort hash, and the salted
  re-hash at the level of "an app-scoped pseudonymous identifier used to measure product usage".
- A lawful basis (e.g. legitimate interest or consent) for the cohort identifier storage MUST be
  documented before Cohort mode is enabled for an app, and the position flips from "no consent
  required" to "consent or legitimate-interest substantiation required".
- A delete/reset path MUST be offered (the SDK's `optOut` — the app persists the choice — plus a
  deletion control in the app).
- The legal basis is the developer's decision; counsel MUST confirm it. EDPB Guidelines 2/2023 v2
  read "access" broadly — strict markets MAY use the per-app `preConsentCollection: .none` mode
  (the SDK sends nothing until the app explicitly enables collection).

**These are proposed positions pending legal review. All of §6 requires counsel sign-off.**

## 7. Guarantees (testable statements)

Each guarantee below is phrased as a testable statement and linked to the issue that enforces it.
These are the acceptance criteria for the privacy architecture; a change that breaks one fails
review.

| ID              | Guarantee (testable statement)                                                                                                                                                                                                                                                                                                                                                                                                                                        | Enforcing issue |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| PRIV-ZIP-001    | After deploy, application code paths in the ingest worker and API never log, persist, or transmit a raw IP address; a request's only network-derived signal is `request.cf.country`. Identifier-bearing fields — including IPs embedded anywhere inside a string — are detected and rejected/dropped before any sink write (see the field-policy section of §2.3 and the privacy audit)                                                                               | #25             |
| PRIV-META-001   | Events are normalized to the coarse buckets defined by the wire schema (ts a multiple of 60 in zero_id; platform/osMajor/deviceClass/appVersion/locale per schema) or dropped                                                                                                                                                                                                                                                                                         | #26             |
| PRIV-PII-001    | Event `name`, `params` (keys AND values, including embedded identifiers anywhere inside a string) and — for `info` events the `value`, for `session` events the `features`, for `value` events the `unit` and `value`, and for `cohort` events the truncated `saltedHash` — are structurally validated and scrubbed against the structural PII pattern list before any persistence; violations are rejected with a documented reason code, never sanitized into place | #27             |
| PRIV-SCHEMA-001 | Batches are rejected at every level for unknown fields (`v`, `appId`, `env`, `sdk`, `privacyMode`, `context`, `events[]`, `params`) — the wire schema is closed                                                                                                                                                                                                                                                                                                       | #28             |
| PRIV-WIRE-001   | Every batch conforms to `batch.v1`: `v` literal 1, `appId` matches `^app_[A-Za-z0-9_-]{8,64}$`, env/platform/deviceClass/locale enums, semver grammar, event-count ≤ 100, ≤ 64 KiB, name grammar, params limits, coarse `ts` in zero_id                                                                                                                                                                                                                               | #37             |
| PRIV-COH-001    | In cohort mode, every event carries a 64-hex `cohortHash` computed as `SHA-256(utf8(identifier + clientSalt))` and the server stores `HMAC-SHA-256(key = per-app secret, message = utf8(cohortHash + appId))` truncated to 32 lowercase hex — never the identifier, never the raw cohortHash, never the per-app secret                                                                                                                                                | #29             |
| PRIV-SALT-001   | Per-app secrets are generated from `crypto.getRandomValues` (on app creation), encrypted at rest (AES-GCM) with the `SALT_ENCRYPTION_KEY` secret, never stored or surfaced in any form other than the encrypted row, and destroyed on app deletion                                                                                                                                                                                                                    | #30             |
| PRIV-KEY-001    | Ingest keys use `pq_ing_<env>_<random>` (SHA-256 hash stored only) and resolve to a per-app record (appId, org, privacy mode, schema mode, plan tier, status) via the KV cache without a D1 round trip on the hot path; a revoked key is rejected within the propagation window                                                                                                                                                                                       | #39             |
| PRIV-ENV-001    | The `env` field is `production`, `testflight` or `debug` (any other value rejected); debug events never consume production quota, are dropped (reason code `E_DEBUG_ALLOWANCE_EXCEEDED`) beyond the per-month debug allowance of 10% of the plan's monthly event limit, and never leak into production scope                                                                                                                                                          | #49             |
| PRIV-SINK-001   | Only scrubbed and re-hashed values may enter any durable sink (EVENTS_QUEUE, ARCHIVE, DLQ) — raw wire batches and raw Zero-ID events never enter a sink. The typed field policies (§2.3, field policies) are applied at the single point before any sink write — the queue-message build — and a structural hit rejects the event rather than silently stripping it                                                                                                   | #13/#38/#40     |
| PRIV-SALT-002   | The cohort event is re-hashed with the app's own per-app secret — never another app's or a fallback; a missing/undecryptable per-app secret fails closed (the cohort batch is rejected outright, never partially accepted)                                                                                                                                                                                                                                            | #12/#30         |
| PRIV-MODE-001   | `apps.privacy_mode` accepts `zero_id` and `cohort` only; new apps default to `zero_id`; a mode switch takes effect for new batches and is recorded in audit                                                                                                                                                                                                                                                                                                           | #31             |
| PRIV-RET-001    | **Enforced from M2 ([#32](#32)); not enforced in M1 (owner decision, 2026-11-27).** Retention is enforced per mode (§2.5 and §3.6); retained rows are scoped to the active retention window and expired rows are purged by the scheduled retention job                                                                                                                                                                                                                | #32             |
| PRIV-SMALL-001  | Aggregates with fewer than 5 contributing events are suppressed (or shown as "<5") in breakdowns, exports and public links                                                                                                                                                                                                                                                                                                                                            | #33             |
| PRIV-DEL-001    | App/organization deletion removes all per-app data (per-app secrets, aggregate rows, audit logs) within 30 days, with a verified purge record                                                                                                                                                                                                                                                                                                                         | #34             |
| PRIV-EU-001     | EU-region data remains physically in the EU for storage and processing (incl. daily aggregates and per-app secrets), verified by EU routing tests                                                                                                                                                                                                                                                                                                                     | #35             |
| PRIV-NAME-001   | Public copy uses Zero-ID / `zero_id` / `zeroId` only; the competitor name never appears outside allow-listed competitor references                                                                                                                                                                                                                                                                                                                                    | #174            |

The #163 privacy audit closes the enforcement loop for these guarantees: it sends realistic traffic through the real ingest handler and scans every store and surface — see [docs/security/privacy-audit.md](../security/privacy-audit.md).

## 8. Mode-switch semantics (implementation notes — #31)

Mode switching is a server-side, owner/admin operation. Clients never self-switch:
the wire batch's `privacyMode` must match the app's approved mode or the batch is
rejected with `E_MODE_MISMATCH` (#31, enforced at the edge via the KV record).

### 8.1 Zero-ID → Cohort (opt-in)

- `POST /v1/apps/{app}/privacy-mode` with `{ "toMode": "cohort" }` records the
  change **pending** in `privacy_mode_changes` and sets `apps.pending_privacy_mode`
  / `apps.pending_effective_at` on the app. The app row keeps `privacyMode = "zero_id"`
  until the change goes live.
- **Effective at the start of the next UTC day** — computed from the service's
  `periodFor("daily", now).end`. The KV record and every ingest
  edge check then switch to `cohort`; cohortHash fields become valid in batches.
- The scheduled cron in `apps/ingest` (`applyPendingModeChanges`, called from the
  `scheduled` handler) flips the app row to the pending mode once the effective
  instant passes, marks the audit row `applied` and republishes the app's active
  ingest-key KV records. One pending change per app — a duplicate request gets `409`.

### 8.2 Cohort → Zero-ID (opt-out)

- Requires the explicit confirmation token `"confirm": "purge-cohort-data"` in the
  request body; anything else gets `409 confirmation_required` and nothing changes.
- **Effective immediately at the edge** — the app row flips to `zero_id`, the active
  KV records are re-published in the same API call, and cohort-derived data is purged
  (or kept where it cannot leave the system — see below).
- The change is recorded with `status = "applied"`, `purge_confirmed_at` set and the
  actor user + timestamp.

### 8.3 What is purged on Cohort → Zero-ID

| Sink             | Handling                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| D1 rollups       | Cohort-derived rows (cohort-only rollup tables/columns, e.g. a future unique-count table) — deleted for the app by the purge seam in `apps/api/src/cohort-purge.ts`. The shared Zero-ID-safe rollup tables (e.g. `rollup_hourly`, `rollup_params_daily`) carry **cohort-derived** rows too, but those rows are aggregate-only and identifier-free in both modes, so the purge never deletes them either; only a cohort-only table is ever purged. |
| Archive (R2)     | **Owner follow-up.** The archive layout (`<env>/<date>/<orgId>/<appId>/<batchId>.ndjson`) does not encode the record kind in the key, so cohort-kind files cannot be listed by prefix without also listing Zero-ID files for the app — the purge would delete Zero-ID data. A layout change (kind in the key, e.g. `<batchId>.cohort.ndjson`) is the clean fix.                                                                                   |
| Analytics Engine | **Owner follow-up (documented).** AE has no delete API and no per-index retention control; cohort data points age out on the rolling 90-day ad-hoc window. No purge is attempted.                                                                                                                                                                                                                                                                 |

### 8.4 Audit trail

Every mode change is recorded in `privacy_mode_changes` with the actor user id,
`requested_at`, `effective_at`, `status` (`pending` | `applied` | `cancelled`) and
(for Cohort → Zero-ID) `purge_confirmed_at`. `GET /v1/apps/{app}/privacy-mode/history`
returns the audit trail for the app — any org membership can read it (never 403;
unknown/not-a-member → 404). `apps.privacy_mode` accepts `zero_id` and `cohort` only
(SQL CHECK constraint + repo layer); new apps default to `zero_id`.

### 8.5 Propagation window

A mode change reaches the edge through the same path as key revocation: the
per-isolate KV cache holds a positive entry for ~5 seconds and KV's own
eventual-consistency window is < 60s — treat ~5s + KV propagation as the upper
bound, not a guarantee. Zero-ID → Cohort changes land at the start of the next
UTC day regardless of when the change was requested.

## 9. Open legal questions

All items below are **blocked on external counsel** (owner: Spyros + external counsel). They are
listed explicitly; none may be marked resolved until counsel signs off on the exact text stored
in the App Store / Play Console metadata.

1. **Apple privacy nutrition label positioning for Cohort mode.** Is the cohort hash "data not
   linked to you" or "data linked to you" in Apple's categories? This determines the App Store
   privacy metadata. (Owner: Spyros + external counsel.)
2. **Google Play data safety positioning for Cohort mode.** Which Play Console data-safety answers
   apply to a pseudonymous app-scoped cohort identifier? (Owner: Spyros + external counsel.)
3. **ATT scope for Zero-ID and Cohort modes.** Is a no-advertising-identifier posture sufficient in
   both modes? (Owner: Spyros + external counsel.)
4. **ePrivacy Art. 5(3) consent basis for the cohort identifier.** Is the identifier storage
   lawful under a legitimate-interest substantiation, or does it require consent and a consent
   banner? (Owner: Spyros + external counsel.)
5. **Data-processing location and EU routing.** Confirm the EU-routing posture in §7's PRIV-EU-001
   is consistent with the actual hosting region and any planned hosting changes. (Owner: Spyros +
   external counsel.)
6. **Trademark/legal clearance of the PeriscopIQ name.** (Out of scope for this spec, tracked
   separately — do not publish marketing or store copy until cleared.)

## 10. References

- Wire schema: `packages/schemas` (`batch.v1`), generated JSON Schema at
  `packages/schemas/json/batch.v1.schema.json`
- SDK behavior spec: `docs/sdk/spec.md`
- Glossary: `docs/concepts/glossary.md`
- Privacy mode naming: #174
