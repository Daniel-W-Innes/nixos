# Navidrome SQLite split-brain — DB moved out from under a running unit — 2026-12-31

- **Systems affected:** `navidrome.service` on melon (v0.65.0, DB `/var/lib/navidrome/navidrome.db`). No outage of the HTTP server itself: the unit stayed `active` with `NRestarts=0` the entire time — the DB under it was gone.
- **Impact:** login broken (`POST /auth/login` 500 → "Unknown error authentication user. Please try again") and library counts frozen at 5,151 of ~71,000 from 2026-12-29 16:02:43 EST → 2026-12-31 16:14:59 EST (~2.5 days, unseen by any alert or monitor). No music or metadata lost — recovered from the clean snapshot.
- **Onset:** 2026-12-29 16:02:43 EST — a partial re-run of the 15:59 fix script `mv`ed the live `navidrome.db*` aside while the service was mid-scan; the 16:03:19 "restart" script used `systemctl start` on the active unit (a no-op).
- **Recovery:** 2026-12-31 16:14:59 EST, `/tmp/navidrome-recovery.sh` — snapshot pair from `/mnt/melon-old/var/lib/navidrome/` (`integrity_check` ok, 2 users, ~71k media rows) → `wal_checkpoint(TRUNCATE)` on the copy → install db only → `chown 989:987` → restart. Verified: `db_model_totals{model="user"} 2`, media 71,497 and climbing via the initial scan, zero `no such table`/`malformed` errors since start.
- **Status:** resolved. Login works with pre-cutover credentials (user confirm). Decoder added to the SQLite section of `docs/debug/postgres.md`; alerting added (`navidrome-down`, `navidrome-no-admin-user`, traefik healthCheck) — pending commit + switch.
- **Methodology:** four parallel lanes (Journal/Loki, Prometheus, config/state, local SSH state) per `docs/debug.md`, plus live verification. All times EST (UTC−5) unless noted.

## 1. Executive summary

Navidrome is the fifth follow-on casualty of the melon cutover's corruption class, and the first that was *not* a re-rsync corruption at the end — the corruption was cleared and a subsequent recovery-script slip did the damage.

The chain: the 2026-12-29 09:57–13:51 EST re-rsync of `/var` from `/mnt/melon-old` dropped the VM-era `navidrome.db`(+wal) onto the metal's live dir (the readarr vector). At 15:37:43 EST the `systemctl restart … navidrome` batch opened the mixed DB and died fatally with `database disk image is malformed` (error 11 — the readarr signature, exactly once). The 15:59 fix script moved the corrupt DB aside, navidrome created a fresh schema, and a full scan began importing tracks (5,151 in 3m20s, zero errors — the DB and the music were fine). Then at **16:02:29 EST a shorter re-run of the fix script moved the live DB files aside again while navidrome was mid-scan**, and the 16:03:19 "restart" script ran `systemctl start` on the active unit — a no-op. Since then, every new SQLite connection created a fresh schema-less file (`no such table: <every table>`, ~2,900 lines/h) while pooled connections kept fds to the renamed inode.

The observable symptoms were both DB-shaped: `db_model_totals{model="media"}` frozen at 5,151 (the gauge is written only at start and after scans — it is *not* a scrape-time collector, so a frozen value looks like a healthy series) and login 500s (`no such table: user`). Neither uptime-kuma's keyword monitor on `/ping` (HTTP 200 throughout) nor any Prometheus rule could see it: navidrome had no alert rules and no traefik healthCheck (`traefik-targets.nix` had enable/host/port only).

Recovery restored the VM-era snapshot DB: users (2), playlists, playcounts/stars, and the 71k media rows all came back; the library paths are unchanged (`/mnt/media/music`, now the local ZFS dataset `main/Storage/Apps/Arr` instead of pumpkin CIFS), so the startup initial scan reconciles rows against the local copy — `tracksMissing=0` on every folder so far.

## 2. Timeline

| Time (EST) | Event | Source |
|------|-------|--------|
| 2026-12-28 11:09–11:18 | VM: navidrome upgrades 0.64.2 → 0.65.0, goose migration to `20261127164354`, 71,022-track library healthy; last VM Prometheus sample 12:52 | journal / Prometheus |
| 2026-12-28 15:22 | VM shutdown (cutover) | Prometheus |
| 2026-12-28 18:21:53 | Metal boot 1, uid 980→989: **no DB present → `Creating DB Schema` (fresh, empty)**; scans finish in 16ms–4.7s against an unmounted library (ZFS `/mnt/media` mounts ~20:28) → `db_model_totals` media 0, user 0 | journal |
| 2026-12-29 09:57–13:51 | sudo re-rsync of `/var` from `/mnt/melon-old` — VM-era `navidrome.db`(+wal) lands on the live dir; Prometheus down 13:00–15:32 inside this window | journal / Prometheus |
| **2026-12-29 15:37:43–45** | `systemctl restart loki forgejo traefik jellyfin influxdb2 navidrome` → first DB open: **`database disk image is malformed` (error 11), fatal exit** — the readarr class hits navidrome | journal |
| 2026-12-29 15:59:20 | Fix-script round 2 (root shell): malformed DB moved aside → **fresh schema**, new JWT secrets, `Full scan required after migration`; scan imports tracks 15:59:25 → 16:02:42 (5,151 tracks, folder-by-folder, zero errors) | journal + zsh history |
| **2026-12-29 16:02:29–39** | **Fix script re-run (shorter): `mv`s the live `navidrome.db`/`-wal`/`-shm` aside while navidrome is mid-scan — no restart in the script** | zsh history |
| 2026-12-29 16:03:19 | "Restart" script runs `systemctl start loki jellyfin navidrome` — **no-op on active units** | zsh history |
| **2026-12-29 16:02:43** | **First `no such table: media_file`; every new SQLite connection hits a fresh empty file; storm ~2.9k/h through 12-31 16:14**; gauge frozen at media 5151 / album 450 / artist 816 / user 0 | journal / Prometheus |
| 2026-12-29 16:29:22 + every 30m | `Error analyzing DB` + `No admin user found!` (`no such table: user`) | journal |
| 2026-12-30 14:39 | `nixos-rebuild switch` restarts navidrome onto the same empty file — still `no such table`; `media_scans` resets | journal / Prometheus |
| 2026-12-31 15:42:52–15:45:09 | User's login attempts: `API: Error authenticating username=daniel error="no such table: user"`; 4× `POST /auth/login` 500 (traefik OTLP confirms from onion) | journal / Loki |
| 2026-12-31 ~15:47–16:10 | Investigation: 4 lanes (Journal/Loki, Prometheus, config/state, SSH state) | — |
| **2026-12-31 16:14:59** | **Recovery: snapshot-vm DB restored (2 users, ~71k rows), navidrome restarts clean; initial scan runs** | journal |
| 2026-12-31 16:15+ | `db_model_totals{model="user"} 2`, media 71,497 and climbing, `tracksMissing=0`, zero errors since start | /metrics + journal |

## 3. Root cause

Single mechanism, two halves:

1. **The re-rsync corruption (readarr class)**: foreign VM-era `navidrome.db`/`-wal` mixed onto the live state dir → error 11 `database disk image is malformed` on first open. This is the fourth confirmed re-rsync casualty (immich, loki WAL, readarr, navidrome) and was fully cleared by the 15:59 move-aside.
2. **The split-brain (new class)**: a fix script was re-run against state it had already fixed. Its `for f in navidrome.db navidrome.db-wal navidrome.db-shm; do mv …` loop renamed the *now-live, working* DB files while navidrome was running and mid-scan, and the companion "restart" used `systemctl start` — which is a no-op on an active unit. SQLite opens by path per connection, so pooled connections kept the old inode (one last successful count at 16:02:45 wrote the frozen gauge values) while every new connection silently created an empty file and every query failed with `no such table`. No error-11, no error-5, no error-14 — `NRestarts=0`, `up=1`, HTTP 200s. The service looked alive to every existing check while its database was gone.

**Why nothing saw it for 2.5 days**: navidrome had no alert rules and no traefik healthCheck (`traefik-targets.nix` had only enable/host/port, so `traefik_service_server_up` has no navidrome series); kuma monitor #6 is a keyword check on `/ping`, which returns 200 through a broken DB; and the frozen `db_model_totals` gauge reads as a healthy series unless you know it is only written at start and after scans. The smoking gun that *was* in the metrics the whole time: `db_model_totals{model="user"} == 0` (a healthy install always has ≥1 user).

## 4. Recovery

`/tmp/navidrome-recovery.sh` on melon (probe → restore → verify, one sudo run, transcript `/tmp/navidrome-recovery-*.out`):

1. `systemctl stop navidrome`; live `navidrome.db*` moved to `*.pre-restore-<ts>` (preserved).
2. Candidates probed on **copies** with `PRAGMA integrity_check` + row counts: current (schema-less), `*.broken-*` (15:59 malformed mix; 16:02 partial-scan, 0 users), snapshot-vm `/mnt/melon-old/var/lib/navidrome/navidrome.db` → **clean, 2 users, ~71k media rows** — chosen.
3. `PRAGMA wal_checkpoint(TRUNCATE)` on the copy → install db only (no `-wal`/`-shm`) → `chown 989:987`, `chmod 600` → `systemctl start navidrome`.
4. Verified: `ActiveState=active`, new MainPID, zero `no such table`/`malformed` since start, `db_model_totals{model="user"} 2`.

Cost: navidrome state rolls back to the VM shutdown (Dec 28 15:22 EST) — but the metal's live DB never held any users anyway, so nothing post-cutover was lost; playlists/playcounts/stars from before the cutover are back.

**Leftovers (preserved, delete after login confirmed):** `/var/lib/navidrome/navidrome.db.pre-restore-*`, `/var/lib/navidrome/navidrome.db.broken-*`, `/tmp/navprobe`, `/tmp/navrestore.*`, `/tmp/navidrome-{probe,recovery}.sh`.

**Watch-item:** periodic scan is DISABLED in the navidrome config, so no scan runs on its own. If the pumpkin→local-ZFS music copy resumes, trigger a scan from the UI after it completes (a scan mid-copy deletes rows for not-yet-copied tracks and re-imports them later without their playcounts).

## 5. Lessons and changes

- **Never `mv` SQLite files under a running unit** — stop it first. SQLite's path-based opens silently create an empty replacement while the process keeps running, which produces a healthy-looking service over a missing database.
- **`systemctl start` is a no-op on an active unit** — a "restart" script must use `restart` (or `stop` then `start`).
- **Frozen gauges ≠ healthy DB.** navidrome's `db_model_totals` is written at start and after scans only; the split-brain presented as a constant, perfectly-scrapeable series for 2.5 days.
- **`db_model_totals{model="user"} == 0` is a strong no-login signature** — now an alert (`navidrome-no-admin-user`, 30m for the fresh-install wizard). Also added: `navidrome-down` (`up == bool 0`, 5m) and a traefik healthCheck (`/rest/ping`, which returns 200 even DB-less — it only catches a dead HTTP server, hence the user-count rule for the DB).
- **Re-run-proof recovery scripts**: the damaging step was a fix script re-run against already-fixed state. Guard loops with existence/preconditions or make scripts idempotent.

## 6. References

- `docs/debug/postgres.md` — SQLite split-brain decoder (this class) + error-11 sequence (the readarr precedent)
- `docs/issues/22-post-cutover-monitor-triage.md` — post-cutover triage, navidrome section
- `docs/reports/2026-12-30-melon-mixed-cluster-recovery.md`, `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md` — the cutover recovery this follows
- `/tmp/navidrome-recovery-20261231-161405.out` on melon — full recovery transcript
