# Postgres specifics that decode symptoms

- **Two kinds of postgres on melon**: the **native cluster** (`postgresql.service`,
  PostgreSQL 17.12, data dir `/var/lib/postgresql/17`, perms 0700 postgres; DBs:
  `immich`, `dawarich`, `postgres`) and the **container clusters**
  (`podman-forgejo-db`, `podman-bookorbit-db`, `podman-audiomuse-postgres`,
  `podman-uptime-kuma-mariadb` is mariadb). Container postgres symptoms route
  through `docs/debug/forgejo.md`/`docs/debug/audiomuse.md`; this file covers the
  native cluster and the cross-cutting corruption class.
- **The mixed-cluster corruption class** (`docs/issues/done/19-…`, `docs/issues/done/21-…`):
  the 2.10 state lift rsynced `/var` into directories where first-boot initdb had
  already run → merged catalogs: VM data files under fresh `pg_control`/catalog
  state. Signatures: `pg_current_xact_id()` tiny while tuples reference VM-era
  xids; missing `pg_subtrans` segments; `xlog flush request … not satisfied`;
  **`unexpected chunk size N (expected M) … in pg_toast_<oid>`** (torn TOAST);
  deparse errors on views (`column X of relation <view> does not exist`,
  `pg_get_serial_sequence`, ruleutils.c). `pg_toast_2618` = **`pg_rewrite`'s
  toast** (OID 2618 — view rule definitions) — a `DROP VIEW` that dies with a
  toast error means the catalog itself is corrupt, not the view's SQL.
- **Decisive checks (cheapest first):** ① `journalctl -u <app> -u postgresql -n 50`
  — the app's failing SQL + the postgres `ERROR`/`STATEMENT` pair. ②
  `su postgres -s /bin/sh -c "psql -d <db> -c '<probe>'"` (needs root — fold into
  a `/tmp` script the user runs with one sudo, per `docs/debug.md` §Workflow
  rules): `SELECT extname, extversion FROM pg_extension;`,
  `SELECT pg_get_viewdef('<view>'::regclass, true)` (the deparse path immich's
  migrations exercise), `SELECT 2618::regclass` (expect `pg_rewrite`). ③
  `pg_controldata <datadir>` — `cluster state: shut down` + a real checkpoint is
  what makes a candidate copy swappable (checkpoint `5/1D7025A0` = the VM copy
  used 2026-12-30). ④ Immich-specific: `ss -tln | grep 2283` (port only binds
  after migrations pass), telemetry targets `up{job="immich"}` (8081/8082),
  kuma `monitor_status{monitor_name="Immich"}` (URL
  `https://immich.lc.brotherwolf.ca/api/server/ping`).
- **The crash-loop signature**: immich migrations fail → microservices worker
  exits 1 → systemd restarts every ~9 s (`Restart=on-failure`, `RestartSec=3`);
  `NRestarts` climbs ~7/min and the port never binds. The unit self-heals the
  moment the underlying DB is fixed — no manual restart needed.
- **The swap pattern (the fix that works)**: stop the app units, stop postgres,
  `mv /var/lib/postgresql/17 /var/lib/postgresql/17.mixed-<date>` (preserve,
  never delete), `cp -a /mnt/melon-old/var/lib/postgresql/17 /var/lib/postgresql/`,
  chown `postgres:postgres`, start postgres, verify (extversions + deparse),
  start the apps. **Cost: every DB in the native cluster rolls back to the VM
  shutdown** (Dec 28 15:41 EST) — state the rollback window explicitly before
  running it. The 2026-12-30 script: `/tmp/immich-fix-a.sh` on melon.
- **Post-recovery smoke-check** (do after any cutover/recovery that touches the
  cluster — this class was invisible until a service happened to re-run
  migrations): `pg_controldata` (`shut down`, real checkpoint) plus
  `SELECT pg_get_viewdef('<view>'::regclass, true)` in **every** database, not
  just the one that prompted the fix.
- **Surgical alternative** (untried, kept for small corruptions): `DELETE FROM
  pg_rewrite WHERE ev_class = '<view>'::regclass;` then `DROP VIEW` + recreate —
  a plain DELETE never reads the toast value, so it skips the corruption; but
  more torn chunks elsewhere means whack-a-mole, so the swap is the fallback.
- **SQLite corruption — the arr-stack analogue of the mixed class** (readarr
  2026-12-31, `docs/issues/22-…`): the 12-29 re-rsync of `/var` dropped the
  snapshot's `readarr.db-wal` (337 frames) next to the live first-boot
  `readarr.db` (different base — 1.46 MB live vs 1.80 MB snapshot) → replaying a
  foreign WAL onto the wrong base db = `SQLite error (11): database disk image
  is malformed in "PRAGMA cache_size=-20000"` every ~10 s. Distinguish from the
  known-noise lock storms: **error 5 `database is locked` = contention (noise);
  error 11 = corruption (real)**. The fix that works: stop the app, move the
  corrupt db/-wal/-shm aside (`corrupt-<date>/`, preserve), test candidates on
  **copies** with `sqlite3 <copy> 'PRAGMA integrity_check;'` (opens read-write so
  any -wal replays into the copy — never integrity_check the live file), then
  `PRAGMA wal_checkpoint(TRUNCATE)` the winning copy and install just the db (no
  -wal). Candidate order: deleted-inode fd rescue (`ls -l /proc/<pid>/fd | grep
  deleted` — only pre-stop) → `/mnt/melon-old/var/lib/<svc>/` db+wal pair →
  newest `Backups/scheduled/*.zip`. Cost: rollback to the snapshot (Dec 28 15:22
  EST). Reference script: `/tmp/readarr-recovery.sh` + result log on melon.
  sqlite3/unzip are not on PATH — use the store paths
  (`ls /nix/store/*-sqlite-*/bin/sqlite3`). Post-restore startup transient
  signatures that are NOT corruption: `SQLite error (1): near "SHOW"` (arr
  postgres-detection probe) and one `error (17): database schema has changed`
  burst (tasks holding prepared statements across the migration).
- **SQLite split-brain — db files moved out from under a running process**
  (navidrome 2026-12-31, `docs/reports/2026-12-31-navidrome-db-move.md`): a fix
  script re-run `mv`ed the live `navidrome.db*` aside while the service was
  mid-scan, and the follow-up `systemctl start` was a no-op on the active unit.
  Signature: `no such table: <every table>` (sqliteCode=1 SQLITE_ERROR) storm
  while the unit shows `NRestarts=0` and an old MainPID — SQLite opens by path
  per connection, so new connections silently create a fresh empty file while
  pooled connections keep the old inode; the data dir mtime marks the moment
  the empty file was created. Metrics tell: navidrome's `db_model_totals`
  gauge is written only at start and after scans (NOT a scrape-time
  collector), so a frozen value is NOT proof of a healthy DB —
  `model="user" == 0` is the no-login signature; auth 500s log
  `no such table: user`. **Rules: never `mv` SQLite files under a running
  unit (stop it first); `systemctl start` does not restart an active unit —
  use `restart`.** Fix = the error-11 sequence above (stop → probe copies →
  snapshot pair from `/mnt/melon-old/var/lib/<svc>/` → `wal_checkpoint(TRUNCATE)`
  → install db only → chown → start). Reference script + transcript:
  `/tmp/navidrome-recovery.sh` / `/tmp/navidrome-recovery-*.out` on melon.
- **Loki WAL / alloy drop signature**: alloy `level=error "final error sending
  batch, no retries left, dropping data" … status=500 … create new segment file:
  open wal/00000001: no such file or directory` = loki's `wal/` dir is missing
  (the 2026-12-29 recovery pass renamed it `wal.broken-*`). Fix: `mkdir -p
  /var/lib/loki/wal && chown -R loki:loki /var/lib/loki && systemctl restart
  loki`; ingestion resumes on alloy's next flush (~5–7 min cadence). Verify with
  `loki_distributor_bytes_received_total` — the Loki 2 name
  `…lines_received_total` does not exist in Loki 3 and silently reads as "no
  ingestion" (learned the hard way 2026-12-30).
- **Not this:** collation-version warnings (`database "immich" has a collation
  version mismatch` — known noise, `docs/debug/known-noise.md`); `FATAL:
  connection to client lost` (crash-looping clients); the postgresql-setup
  `ExecStartPost` vchord `ALTER EXTENSION UPDATE`/reindex runs at every postgres
  start and is normal.
