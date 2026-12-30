# Melon cutover — mixed-cluster state corruption in container databases — 2026-12-29/30

- **Systems affected:** the container postgres clusters of forgejo, bookorbit, and audiomuse (and later the native `postgresql.service` cluster — see the immich report); blast-radius damage in podman/netavark/aardvark-dns and the uid-shift ownership storm
- **Impact:** forgejo and bookorbit failed their startup migrations and were down until their pgdata was swapped for the snapshot copy; audiomuse was rebuilt; assorted podman/network casualties; no service data lost (the VM zvol snapshot held clean-shutdown copies for forgejo/bookorbit)
- **Onset:** first boot after cutover, 2026-12-28 19:02 EST — every container postgres that first-boot initdb'd before the state lift
- **Recovery:** swap-from-snapshot for forgejo + bookorbit; relfilenode-surgery rebuild for audiomuse; nft/aardvark/podman cleanup; concluded ~2026-12-30 14:20 EST
- **Status:** resolved. The class, playbook, and remaining repo-level fixes are tracked in `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md`; the follow-on immich + loki casualties have their own report (`docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`)
- **Methodology:** recovery executed 2026-12-29/30 (user at the helm, claude assisting); this report consolidates the timeline from the plan's execution log, issue 19, and the post-hoc observability reconstruction. All times EST (UTC−5) unless noted.

## 1. Executive summary

The 2.10 state lift rsynced `/var` from a crash-consistent zvol snapshot into directories on the new host where **first-boot container starts had already run initdb** (fresh empty bind mounts). The rsync merged the VM's files into the fresh clusters, producing **mixed clusters**: VM data files (heaps, toast, data) under fresh `pg_control`/catalog files. The tell: `pg_current_xact_id()` in the low thousands while data tuples referenced VM-era xids (bookorbit's ~255k, forgejo's millions).

Per service, the damage presented differently: forgejo's migrations failed on an orphan composite type (`type "action_run" already exists`) with 123 tables sitting empty as a fresh schema; bookorbit had the same mix plus crash-consistent damage (missing `pg_subtrans` segments, partial-WAL flush errors, `pg_attribute` holes, a missing toast chain); audiomuse's snapshot cluster was crash-consistent with a truncated WAL, so it couldn't be swapped at all. The snapshot itself was mostly complete — forgejo and bookorbit's snapshot postgres had clean `shut down` state, so **swapping the whole pgdata for the snapshot's copy** recovered them; audiomuse was rebuilt from CSV exports + relfilenode surgery. The podman/nft/DNS layer had its own blast radius: stale netavark DNAT shadow rules, an aardvark-dns that predated the network recreation, orphan bridges, and the uid-shift ownership storm (deleting `calibre.nix` changed the user set, shifting auto-allocated uids under the rsynced state).

The follow-on discoveries (same corruption class in the native postgres cluster — immich — and the loki WAL casualty) are documented in the companion report.

## 2. Timeline

| Time (EST) | Event | Source |
|------|-------|--------|
| 2026-12-28 15:22 | VM stopped (2.1); the VM-side postgres clusters' last write (the copied dir's mtime) | plan 2.1 / swap script |
| 2026-12-28 18:56:53 | First boot of the new host (node_boot_time 23:56:53Z) | Prometheus |
| 2026-12-28 19:02–19:03 | postgresql + redis-immich start; postgresql-setup preStart runs | journal |
| 2026-12-28 21:15 | 2.8 scrub started then stopped (per plan option; re-runs next Sunday) | plan log |
| 2026-12-28 22:41 | immich-server's first healthy start (17h18m run) | journal |
| 2026-12-29 (day) | Recovery pass: mixed-cluster fixes for forgejo/bookorbit (pgdata swaps), audiomuse rebuild, podman/nft/DNS cleanup, arr keys restored from `/mnt/melon-old` config.xml | issue 19 |
| 2026-12-29 15:37–16:03 | 10× jellyfin coredumps (self-recovered, same window) | journal |
| 2026-12-29 15:59 | Recovery-window restart cluster: loki restarts (WAL dirs renamed `wal.broken-*`), immich-server restarts — its crash loop begins | journal |
| 2026-12-29 20:55–21:01 | gitea-runner-melon restart loop (~2.4 s cycle, counters 30557+); recovered | journal |
| 2026-12-29 20:58 – 2026-12-30 10:16:27 | uptime-kuma down 13h18m (start-pre mariadb wait loop, DNAT damage); recovered | journal |
| 2026-12-30 13:44–13:46 | bookorbit-db PG16 abort loop (`xlog flush request … not satisfied`); self-recovered | journal |
| 2026-12-30 ~14:20 | Recovery concluded — all services up | memory |
| 2026-12-30 15:05 / 15:22 | Loki wal repaired / immich cluster swapped (companion report) | ssh |

## 3. Root cause and fixes

| # | Damage | Fix | Where |
|---|--------|-----|-------|
| 1 | Mixed clusters: VM data files under fresh initdb catalogs (all container postgres) | **Swap-from-snapshot**: stop container, move live pgdata aside, `cp -a` the snapshot's pgdata in, chown, start. Only valid for clean-shutdown candidates — verify `pg_controldata` (`shut down` + plausible NextXID) first | forgejo, bookorbit — issue 19 |
| 2 | Crash-consistent snapshot cluster (audiomuse): truncated WAL, corrupted catalogs | **Rebuild**: `COPY (SELECT * FROM t) TO STDOUT CSV` every live table (bypasses pg_dump's dependency walk), fresh DB, relfilenode surgery for lost tables, CSV re-import | audiomuse — issue 19 |
| 3 | Stale-xmax markers (UPDATE/VACUUM/REINDEX hang forever) | COPY round-trip (SELECT reads fine, drop/recreate, COPY back) | issue 19 |
| 4 | Missing `pg_subtrans` segments | Zero-fill the segment files; segment numbering covers 65536 xids/file | issue 19 |
| 5 | Partial-WAL flush errors (data-page LSNs beyond the copied WAL) | `pg_resetwal -f` as the image's postgres uid | issue 19 |
| 6 | Stale netavark DNAT shadow rules (old-generation rules first in chain) | Delete by handle: `nft -a list table inet netavark` → `nft delete rule … handle N` | issue 19 |
| 7 | Aardvark-dns predating network recreation | Fix `/run/containers/networks/aardvark-dns/<net>` nameserver line, kill aardvark (podman respawns it) | issue 19 |
| 8 | Zombie postgres backends holding locks (podman `timeout` kills only the client) | Always terminate backends, never just the client | issue 19 |
| 9 | "Regenerated" arr API keys caused false 401 churn mid-recovery | Migrated `config.xml` keys were valid all along — restore from `/mnt/melon-old`; **no agenix rekey was ever needed** | issue 19 |

### Ruled out

- **Full rebuilds for forgejo/bookorbit** — their snapshot clusters were clean (`shut down`, real NextXIDs); the swap recovered everything including real data (2 repos / 4,180 metadata rows)
- **Snapshots as a whole** — the snapshot was mostly complete; only audiomuse's was crash-consistent
- **agenix rekey** — never needed; the arr 401s were mid-recovery key regens

## 4. Verification

- forgejo: VM data (2 repos), migrations clean, `forgejo-dump` produces a good tarball, runner Declare 200s
- bookorbit: VM data (4180 metadata rows), migrations complete, "Nest application successfully started", published port answering
- audiomuse: score 68,808 / playlist 1,175 / app_config 356 rows recovered; embeddings, chromaprint, ivf_dir re-imported; all startup indexes loaded; `/api/health` 200
- arr: all four apps authenticate with the migrated keys; three exportarr targets green (lidarr's pending queue drain)
- `systemctl --failed` empty except pia-port-forward (issue 20)

## 5. Lessons

- **The recovery audit missed the native `postgresql.service` cluster** — the container clusters were checked and recovered, but `/var/lib/postgresql/17` carried the same class and surfaced a day later as the immich crash loop (companion report). Any cutover recovery playbook must enumerate *every* state dir first-boot could have initialized.
- **`pg_controldata` + a clean snapshot beats surgery** — verify clean-shutdown state before choosing the swap; it turned two multi-hour forensic recoveries into a copy.
- **The toolkit generalizes**: the catalog-surgery and COPY round-trip techniques in issue 19 are the reference for any future corrupted-cluster work (`docs/debug/postgres.md`).
- **Collateral has a long tail** — DNAT/aardvark/uid-shift damage kept surfacing for two days after the main fix (uptime-kuma 13h18m outage, gitea-runner loop, bookorbit-db aborts). A post-recovery monitor sweep (issue 22) is part of the playbook now.

## References

- `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md` (tracking entry + playbook)
- `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md` (companion: native cluster + loki)
- `docs/debug/postgres.md` (decoder)
- `docs/melon-bare-metal-plan.md` (execution log)
- `docs/issues/22-post-cutover-monitor-triage.md` (monitor sweep)
