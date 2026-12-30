# Immich `pg_rewrite` toast corruption — native postgres mixed-cluster casualty — 2026-12-30

- **Systems affected:** `immich-server.service` on melon (crash loop, ~9.3 s cycle, 28 h); the native postgres cluster `/var/lib/postgresql/17` (DBs `immich` 1.3 GB, `dawarich` 26 MB); second casualty found during diagnosis: `loki.service`/`alloy.service` (all journal ingestion from melon lost)
- **Impact:** immich unavailable from 2026-12-29 15:59 EST → 2026-12-30 15:22 EST (traefik 502s; uptime-kuma monitor #7 Failing every 60 s from 10:17 EST). Loki received no melon logs from ~14:45Z 2026-12-30 (and degraded earlier). No photo data lost — media lives on `/mnt/immich`; the DB rollback (see Recovery) lost ~24 h of metadata for immich and dawarich.
- **Onset:** 2026-12-29 15:59:55 EST — immich-server restarted at 15:59:30 (recovery-window activity, trigger unjournaled) and its startup migration introspection hit the corruption; the previous run (17h18m from Dec 28 22:41) had passed because migrations were already applied.
- **Recovery:** swapped the whole native cluster for the VM's clean-shutdown copy from `/mnt/melon-old` (the forgejo/bookorbit pattern from `docs/issues/done/19-…`), after `pg_controldata` verified `shut down`. Corrupt cluster preserved as `/var/lib/postgresql/17.mixed-20261230`. Immich came up ~5 s after postgres — no restart needed. Loki fixed separately (recreated missing `wal/`).
- **Status:** resolved. Follow-ups tracked in `docs/issues/done/21-immich-pg-rewrite-toast-corruption.md` (all closed).
- **Methodology:** four parallel lanes (Journal/Loki, Prometheus/traefik, config/state, local SSH state) per `docs/debug.md`, plus live verification. All times EST (UTC−5) unless noted.

## 1. Executive summary

immich-server entered a systemd crash loop on 2026-12-29 15:59:55 EST: every startup ran immich 3.4.2's Drizzle migration introspection, which calls `pg_get_serial_sequence` over every relation in the `immich` database. On the relation `vchordrq_sampled_queries` (VectorChord's query-sampling view) it died with `PostgresError 42703: column "schema_name" of relation "vchordrq_sampled_queries" does not exist` (ruleutils.c). The view's rule definition in `pg_rewrite` was **torn**: the first repair attempt (`DROP VIEW` + recreate) failed with `unexpected chunk size 618 (expected 1996) in chunk 1 of 4 for toast value 18304 in pg_toast_2618` — `pg_toast_2618` is the TOAST table of **`pg_rewrite` (OID 2618)**, and even `DROP VIEW` reads the rule during its dependency scan.

This is the fourth member of the cutover's mixed-cluster corruption class (`docs/issues/done/19-…`): the 2.10 state lift rsynced `/var` into directories where first-boot initdb had already run, merging VM data files with fresh catalog state. The three container postgres clusters (forgejo, bookorbit, audiomuse) were recovered in the 2026-12-29/30 pass; **the native `postgresql.service` cluster was never checked** — its immich database carried the same corruption, presenting not as missing tables but as an unreadable catalog toast value.

The fix was the proven one: swap the whole cluster for the VM's clean-shutdown copy (`pg_controldata`: `shut down`, checkpoint 5/1D7025A0). Cost: `immich` and `dawarich` database state rolled back to the VM shutdown (Dec 28 15:22 EST — the copied cluster's mtime) — the corrupt-but-online window's writes are gone; photos on `/mnt/immich` were never at risk.

The outage was silent to every alert except uptime-kuma: the `immich@file` traefik target has **no `healthCheck`**, so `traefik-backend-down` is structurally blind to it (`traefik_service_server_up` has no immich series at all). Follow-up: `healthCheck` added 2026-12-30, pending commit + switch (`docs/issues/done/21-…`).

**Second casualty found during diagnosis:** every Loki query in the first hour returned zero lines. Root cause: the 2026-12-29 recovery pass renamed loki's WAL dirs to `wal.broken-20261229-*` and the service never recreated `wal/`, so every alloy push 500'd (`create new segment file: open wal/00000001: no such file or directory`) and alloy dropped all batches — melon's observability was blind for ~25 h. Fixed 2026-12-30 15:04–15:05 EST by recreating `wal/` + chown + restart; ingestion verified 15:20 EST.

## 2. Timeline

| Time (EST) | Event | Source |
|------|-------|--------|
| 2026-12-28 19:02–19:03 | Post-cutover first boot: postgresql + redis-immich start; postgresql-setup runs the vchord `ALTER EXTENSION UPDATE`/reindex preStart | journal |
| 2026-12-28 22:41 | immich-server starts, serves normally (17h18m run) | journal |
| 2026-12-29 12:08 | Loki begins logging WAL permission-denied errors (old PID) | journal |
| 2026-12-29 14:00:21–57 | redis-immich BGSAVE `Permission denied` burst + immich MISCONF (self-healed by Dec 30 04:19; precursor, not causal) | journal |
| 2026-12-29 14:03:30 | alloy starts dropping batches (loki 500s) — observability begins degrading | journal |
| **2026-12-29 15:59:20–30** | **Recovery-window restart cluster: loki restarts (its WAL dirs renamed `wal.broken-*`), immich-server restarts** | journal |
| **2026-12-29 15:59:55** | **First `PostgresError 42703 … vchordrq_sampled_queries`; migrations fail; crash loop begins (~9.3 s cycle)** | journal |
| 2026-12-29 16:03:33 | immich-machine-learning restarts cleanly (NRestarts=0 forever after); 5 jellyfin coredumps same minute (separate, self-recovered) | journal |
| 2026-12-29 20:58–2026-12-30 10:16 | uptime-kuma itself down 13h18m (mariadb DNAT wait loop — issue-19 netavark class; recovered at 10:16:27) | journal |
| 2026-12-30 10:17:17 | kuma monitor #7 'Immich' Failing: 502 every 60 s (283 lines by 14:59) | journal |
| 2026-12-30 14:39:19 | `scrape_timeout` switch; prometheus restarts; immich restart counter resets (loop predates the switch by ~22.5 h) | systemd |
| 2026-12-30 14:47–15:00 | Last alloy drop errors before the loki fix | journal |
| 2026-12-30 15:04–15:05 | Loki `wal/` recreated + restart (user-approved repair); ingestion verified ~15:20 | ssh |
| 2026-12-30 15:09–15:11 | First immich fix attempt (drop + recreate view) fails: `unexpected chunk size 618 (expected 1996) … pg_toast_2618` — true root cause discovered | ssh |
| 2026-12-30 15:19–15:22 | Cluster swap (user-approved, `/tmp/immich-fix-a.sh`); immich up at 15:22:01, `:2283/api/server/ping` 200 ~5 s later | ssh |
| 2026-12-30 15:23 | kuma monitor #7 green; telemetry 8081/8082 `up=1`; NRestarts=0 | Prometheus |

## 3. Root causes and fixes

| # | Root cause | Fix | Where |
|---|-----------|-----|-------|
| 1 | Mixed-cluster corruption in the **native** postgres cluster (the un-recovered fourth member of the issue-19 class): the `immich` DB's `pg_rewrite` toast value was torn (`pg_toast_2618`, chunk-size mismatch), so immich's startup migration introspection failed on `vchordrq_sampled_queries` and the server exited 1 before binding :2283 | Swap the whole cluster for the VM's clean-shutdown copy from `/mnt/melon-old` (verify `pg_controldata` = `shut down` first); preserve the corrupt copy as `17.mixed-20261230`; never delete | `/tmp/immich-fix-a.sh` on melon |
| 2 | Loki's `wal/` dir was missing (recovery pass renamed it `wal.broken-*`), so every push 500'd and alloy dropped all journal batches — melon observability blind ~25 h | Recreate `wal/`, `chown -R loki:loki`, restart loki; verify via `loki_distributor_bytes_received_total` (the pre-3.x name `lines_received_total` no longer exists) | done 2026-12-30 15:05 |
| 3 | `immich@file` traefik target has no `healthCheck` → `traefik_service_server_up` has no immich series → `traefik-backend-down` alert structurally blind; only uptime-kuma caught the outage | **Done:** `healthCheck` (`/api/server/ping`, 10 s) added to the immich entry in `generic/server/traefik-targets.nix` 2026-12-30 — pending commit + switch | `docs/issues/done/21-…` |

### Ruled out

- **The 19:35Z switch** — loop predates it by ~22.5 h; the switch only reset the restart counter
- **OOM / CPU / disk** — no oom kills, 41 GB mem free, `/` 77% free, `/mnt/immich` 91% free; the load spike (arr stack) started hours after the loop
- **postgres / redis / ML service failures** — all `NRestarts=0`, up since Dec 28 19:02–19:03; ML answered on :3003 throughout
- **uptime-kuma staleness** — monitor #7 truthful (kuma's own 13h18m outage was separate and self-recovered)
- **Version drift** — vchord extversion 1.1.1 on both sides; the VM copy's view deparses cleanly; the torn TOAST value, not signature drift, was the failure
- **redis BGSAVE permission error (Dec 29 14:00)** — self-healed by Dec 30 04:19; happened hours before onset

## 4. Lessons

- **The issue-19 recovery pass checked the container clusters but not the native `postgresql.service` cluster.** Any future recovery audit must include `/var/lib/postgresql/17` (and every other state dir that first-boot could have initdb'd before the lift).
- **"Stale view definition" was a red herring hiding data corruption.** The deparse error (`column X does not exist` on a view relation) looked like extension drift; the toast error on `DROP VIEW` was the real signature. When a catalog read fails on a *view*, suspect `pg_rewrite` toast corruption and check `pg_controldata` + the snapshot copy.
- **A crash-looping unit with `Restart=on-failure` self-heals the moment the underlying fix lands** — no manual restart needed (both the swap and the loki restart confirmed this pattern).
- **Verify metric names against the running Loki major version** — `loki_distributor_lines_received_total` (Loki 2) → `…bytes_received_total` (Loki 3); a missing metric silently reads as "no ingestion".
- **The alerting blind spot cost 28 h of detection**: kuma was down for the first 13 h of the outage and no Grafana alert covers immich. The healthcheck follow-up closes this.

## References

- `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md` (the class + swap pattern)
- `docs/issues/done/21-immich-pg-rewrite-toast-corruption.md` (follow-ups, closed)
- `docs/debug/postgres.md` (new decoder)
- `docs/melon-bare-metal-plan.md` (execution log, 2.12 recovery entry)
- `generic/server/traefik-targets.nix` (immich target — healthcheck added 2026-12-30)
