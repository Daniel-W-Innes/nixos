# Post-cutover monitor triage — Readarr resolved, Stalwart 404

**Open.** Opened 2026-12-30. After the 2026-12-30 10:16 EST uptime-kuma
recovery, a sweep of monitor state found several failing monitors; most
self-recovered during the day. This issue tracks the two that did not, plus the
gitea-runner note.

### Current state (2026-12-30 15:33 EST, `monitor_status{job="uptime-kuma"}`)

Still failing:

| Monitor | Signal | Notes |
|---|---|---|
| ~~#18 Readarr~~ | ~~503 on `https://readarr.lc.brotherwolf.ca/ping`~~ | **RESOLVED 2026-12-31** — see below. |
| #39 Stalwart | 404 on `https://stalwart.lc.brotherwolf.ca/healthz/live` | 404 (not 5xx) suggests the app is up but the endpoint path is wrong for stalwart 1.x — likely a monitor-config fix, not an outage. Check what the 1.x health path is. |
| #20 Pumpkin | EHOSTUNREACH | Expected — pumpkin is dark post-cutover; retire at plan step 3.1. |
| #30 Arr (group) | red | Follows Readarr. |

Recovered on their own during 2026-12-30 (were failing at 10:17 EST, green by
15:33): #13 Forgejo Server, #28 Bookorbit, #34 Forgejo Runner, #32 Media
(cleared when immich came back), #35 Forgejo group.

### Readarr — RESOLVED 2026-12-31 (SQLite mixed db/WAL corruption)

Readarr was healthy for 19 h after cutover boot, then a 2026-12-29 re-rsync of
`/var` from `/mnt/melon-old` (sudo `rsync -aHAX --numeric-ids`, 09:57–13:51 EST,
a re-run of the 2.10 state lift) dropped the snapshot's `readarr.db-wal`
(337 frames) next to the **live first-boot `readarr.db`** and flipped the data
dir to VM-era ownership (982:980) under the running process. Timeline: 14:11:36
first failure (SQLite error 14 EACCES — readarr 984 can't traverse its 0700
dir); ~15:37:36 ownership restored → first open replays the foreign WAL onto
the wrong base db (1.46 MB live vs 1.80 MB snapshot) → `SQLite error (11):
database disk image is malformed in "PRAGMA cache_size=-20000"` every ~10 s
(50k lines) → traefik `readarr@file` alert at 15:42 EST (20:42Z). The SQLite
analogue of the issue 19 mixed-cluster class, and the fourth follow-on casualty
(immich, loki wal, readarr).

Fix (2026-12-31 09:42 EST, `/tmp/readarr-recovery.sh` on melon): stop unit →
preserve corrupt files in `/var/lib/readarr/corrupt-20261231/` → `PRAGMA
integrity_check` on copies of candidates (fd rescue missed — no deleted inodes
held; snapshot pair clean; newest zip 2026-12-22 not needed) →
`wal_checkpoint(TRUNCATE)` the snapshot copy → install db only, chown 984:985 →
start. Cost: readarr rolls back to VM stop (Dec 28 15:22 EST); the ~19 h of
post-cutover activity lives in the preserved corrupt db if `.recover` salvage
is ever wanted. Verified: `/ping` 200, `traefik_service_server_up=1`, alert
resolved, monitors #18/#30 green; only benign startup transients in the
journal (postgres-probe `SHOW server_version`, one error-17 schema-changed
burst, indexer catch-up timeouts). Decoder: SQLite section of
`docs/debug/postgres.md`.

### gitea-runner note

`gitea-runner-melon.service` had a restart loop 2026-12-29 20:55–21:01 EST
(exit 1, ~2.4 s cycle, restart counters 30557–30565 — the counter is historic,
the loop was ~6 min). Monitor #34 is green now; confirm the unit's NRestarts
stopped climbing before closing this.

### Triage steps

- [x] **Readarr**: RESOLVED 2026-12-31 — SQLite mixed db/WAL corruption, restored
      from the `/mnt/melon-old` snapshot pair (see above).
- [ ] **Stalwart**: confirm the app is up (`stalwart.service` or container) and
      find the correct healthz path for stalwart 1.x; update the monitor URL in
      uptime-kuma (state DB, not the flake).
- [ ] **Pumpkin**: leave until 3.1 retires it.
- [ ] **gitea-runner-melon**: verify no current restart loop.

### References

- `docs/debug/known-noise.md` (grafana/lidarr/prowlarr/gotify traefik health-check
  flapping is the noise class — Readarr's is distinct: the alert is firing with
  a steady backend-down state)
- `docs/melon-bare-metal-plan.md` step 3.1 (monitor retirement)
- `docs/reports/2026-12-30-melon-mixed-cluster-recovery.md` (the recovery this
  triage follows)
