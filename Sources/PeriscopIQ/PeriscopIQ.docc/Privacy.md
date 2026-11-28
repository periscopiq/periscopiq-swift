# Privacy modes

Zero-ID is the default. Events stay in volatile memory, timestamps are rounded
to whole minutes, and no identifier or event state is persisted.

Cohort mode is available only for server-approved apps. It derives a cohort
hash from the configured identifier source; the raw identifier is never sent.

Diagnostics are separately and individually disabled by default. Enabling
them does not change the app's privacy mode or server-side diagnostics
setting.
