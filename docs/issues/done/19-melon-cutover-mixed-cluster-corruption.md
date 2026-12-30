# Melon cutover — mixed-cluster state corruption in container databases (recovered 2026-12-30)

**DONE 2026-12-30.** Recovery applied 2026-12-29/30; the data plane is fully
recovered. All repo follow-ups fixed, committed (`242ffd7`), and deployed with
the 2026-12-30 16:1x switch (uid pins live, transmission boot-ordering live,
`zfs-import-main.service` active). Only a trivial sudo-only cleanup residue
remained (see the checklist); `/mnt/melon-old` stays mounted as the real
backup. The class, recovery playbook, and toolkit below remain the reference
for corrupted-cluster work (`docs/debug/postgres.md` links here).

### Problem

The 2.10 state lift rsynced `/var` from a crash-consistent zvol snapshot into
directories on the new host where **first-boot container starts had already run
initdb** (fresh empty bind mounts). The rsync merged the VM's files into the fresh
clusters: the result was **mixed clusters** — VM data files (heaps, toast, data)
under fresh `pg_control`/catalog files. The signature that identified it:
`pg_current_xact_id()` in the low thousands while data tuples referenced VM-era
xids (e.g. bookorbit's ~255k, forgejo's would have been millions).

Per-service outcomes:

- **forgejo** — migrations failed with `type "action_run" already exists` (orphan
  composite type, table missing); 123 tables were an *empty* fresh-initdb schema
  while the real data sat unused in the same dir. Recovered by swapping the whole
  pgdata for the snapshot's copy.
- **bookorbit** — same mixed state plus crash-consistent damage in the live copy:
  missing `pg_subtrans` segments (`could not access status of transaction`),
  `xlog flush request … not satisfied` (data-page LSNs beyond the partially-copied
  WAL), `pg_attribute` holes (14 columns of `book_metadata` missing), a missing
  toast chain. Recovered by swapping the whole pgdata for the snapshot's copy
  (which had been shut down cleanly — `pg_controldata` said `shut down`,
  NextXID 265771, and every table read clean).
- **audiomuse** — its snapshot cluster was crash-consistent (not clean) with a
  truncated WAL, so the swap wasn't viable; rebuilt instead (see Fix).
- **arr apps** — API keys regenerated mid-recovery made the migrated `config.xml`
  keys look invalid ("unexplained" 401s). The migrated keys were valid all along;
  restoring them from `/mnt/melon-old/…/config.xml` fixed every consumer. **No
  agenix rekey was ever needed.**
- **podman/nft/DNS** — the storage nuke's blast radius: stale netavark DNAT
  shadow rules (first-match in the chain), a pre-nuke aardvark-dns that didn't
  know the recreated networks, orphan bridges, and the uid-shift ownership storm
  (see below).
- **native postgres (immich + dawarich)** — the fourth member, discovered
  2026-12-30 when immich-server's startup migration introspection died on
  `pg_rewrite` **TOAST corruption** (`pg_toast_2618`, `unexpected chunk size 618
  (expected 1996)`) — even `DROP VIEW` failed reading the torn rule. Recovered by
  the same whole-pgdata swap from the clean-shutdown VM copy. Full write-up:
  `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`; follow-ups in
  `docs/issues/done/21-immich-pg-rewrite-toast-corruption.md`.

### Fix

- **Swap-from-snapshot** (forgejo, bookorbit): stop the container, move the live
  pgdata aside, `cp -a` the snapshot's pgdata into place, chown to the image's
  postgres uid, start. Verify `pg_controldata` (`shut down`, plausible NextXID)
  **before** choosing this path — it only works for cleanly-shutdown clusters.
  After the swap, let the app's own migrations run over the real data
  (bookorbit's `book_files` FK migration then passed with zero orphans — the
  "orphan rows" were artifacts of the mixed cluster).
- **Audiomuse rebuild** (crash-consistent source): export every live table via
  `COPY (SELECT * FROM t) TO STDOUT CSV` (bypasses pg_dump's dependency
  resolution, which fails on corrupted catalogs), create a fresh DB, rebuild the
  lost tables via **relfilenode surgery** (create the table with the exact old
  schema from `pg_attribute` of the dead relid, `UPDATE pg_class SET relfilenode
  = <old file>`, `REINDEX`), re-import the CSVs, swap DB names.
- **Catalog surgery toolkit** (worked when needed): direct `DELETE`/`UPDATE` on
  pg_class/pg_type/pg_index/pg_depend/pg_constraint by dead oid (DDL like
  `DROP TYPE` fails with `cache lookup failed` on corrupted dependency graphs;
  DML works); reconstructing missing `pg_attribute` rows by copying storage
  flags from a same-typed column; `REINDEX` of a system-catalog index to clear
  stale unique-index entries (works where the heap itself is consistent).
- **Stale-xmax markers** (crash-consistent heap files): tuples whose `xmax` is a
  VM-era xid treated as in-progress forever make UPDATE/VACUUM/REINDEX hang with
  `WARNING: concurrent delete in progress`. Workaround: **COPY round-trip** —
  `\copy` the table out (SELECTs read fine), drop/recreate, `\copy` back.
- **Missing pg_subtrans segments** (`could not access status of transaction`):
  zero-fill the missing segment files (`dd if=/dev/zero bs=262144`, chown to the
  image's postgres uid) — zero = "no subtransaction record", resolved via the
  top-level xid. Segment numbering covers 65536 xids per file; compute from the
  failing xid, don't trust a fresh cluster's low `pg_current_xact_id()`.
- **Partial-WAL flush errors** (`xlog flush request … not satisfied`): the rsync
  exit-23 partial transfer left data pages with LSNs beyond the copied WAL.
  `pg_resetwal -f` (run **as the image's postgres uid**) resets the WAL.
- **Stale netavark DNAT shadow rules**: old-generation rules sit *first* in the
  nft chain and shadow the fresh ones (published ports connect to dead IPs).
  Delete by handle (`nft -a list table inet netavark`, then
  `nft delete rule inet netavark <chain> handle N`).
- **Aardvark-dns**: a single global process serves all networks; one that
  predates a network recreation won't listen on the new bridge (ECONNREFUSED on
  container DNS). Fix `/run/containers/networks/aardvark-dns/<net>` (first line =
  nameserver IP; drop zombie container lines) and `kill` the aardvark pid —
  podman respawns it with the corrected config.
- **Zombie backends**: `timeout` kills the *client*, not the postgres backend —
  blocked statements keep their locks and queue up forever. Always
  `pg_terminate_backend` the `query LIKE …` matches, not just the client.
- **arr keys**: see `docs/issues/` — the migrated config.xml keys were correct;
  restore from `/mnt/melon-old` rather than regenerating.

### Remaining follow-ups (repo-level)

- [x] **Pin the module uids in the flake** to the current live values —
  `generic/server/uid-pins.nix` pins every config-created melon user that
  nixpkgs doesn't fix (radarr/sonarr/lidarr/transmission/postgres/media,
  grafana/prometheus, nixbld are nixpkgs-fixed) to the live `/etc/passwd`
  values, verified 2026-12-30 against melon (`nix eval` diff = all match).
  Working tree; commit + switch pending.
- [x] **Transmission boot-ordering** — forensics: the 2026-12-28 cutover boot
  failed the netns build at 19:02:43 on host-side DNS (`could not resolve
  openvpn remote ca-montreal.privacy.network`), which cancelled
  `transmission.service` with result `dependency` (never re-queued) until a
  manual start 2026-12-30 09:54; the netns only succeeded at 19:15:01 when the
  `*:0/15` port-forward timer re-pulled the chain. Fix in `arr.nix`: the netns
  unit now `wants`/`after` `network-online.target`, and both the netns and
  openvpn units `uphold` transmission so a later activation re-pulls a
  cancelled job (the uptime.nix mariadb pattern). Working tree; commit +
  switch pending.
- [x] **Deploy `scrape_timeout = "60s"`** on the exportarr job — deployed
  2026-12-30 (switch 14:39 EST). Necessary but not sufficient: the queue sweep
  (~135 pages × ~4 s) takes ~10 min, so no timeout completes; the target should
  self-heal as lidarr drains its import backlog (plan 2.12 entry).
- [x] Cleanup — the listed artifacts were already gone when checked 2026-12-30
  (`/root/audiomuse-recovery-backup`, `/root/forgejo-recovery`,
  `/var/lib/forgejo/postgres.fresh-empty`, `/var/lib/bookorbit/postgres/pgdata.mixed`
  all missing). One root-owned empty dir remains, and the `audiomusedb_corrupt`
  DB couldn't be checked without sudo — finish with
  `sudo rmdir /var/lib/bookorbit/pgdata.backup-20261230` and
  `sudo podman exec <audiomuse-postgres-container> psql -U audiomuse -d postgres
  -c "DROP DATABASE audiomusedb_corrupt"` if it still exists.
  `/mnt/melon-old` stays mounted as the real backup.
- [x] Post-incident report: `docs/reports/2026-12-30-melon-mixed-cluster-recovery.md`.
- [x] **`boot.zfs.extraPools = [ "main" ]` on melon** — uncommented in
  `generic/server/zfs.nix` (2026-12-30, working tree). Commit + switch before
  the next reboot: a reboot without the boot-time pool import drops the pool.
  (The immich/loki leftovers — `wal.broken-*`,
  `/var/lib/postgresql/17.mixed-20261230` — are tracked in `docs/issues/done/21-…`.)

### Verification

- forgejo: VM data (2 repos), migrations clean, `forgejo-dump` produces a good
  tarball, runner Declare 200s.
- bookorbit: VM data (4180 metadata rows), migrations complete, "Nest
  application successfully started", published port answering.
- audiomuse: score 68,808 / playlist 1,175 / app_config 356 rows recovered;
  embeddings, chromaprint, ivf_dir re-imported; all startup indexes loaded;
  `/api/health` 200.
- arr: all four apps authenticate with the migrated keys; three exportarr
  targets green (lidarr's pending the timeout deploy); `systemctl --failed` is
  empty except pia-port-forward (issue 20).

### References

- `docs/melon-bare-metal-plan.md` (execution log, 2.12 recovery entry)
- `docs/issues/20-pia-port-forward-san-mismatch.md`
- `docs/debug/prometheus.md`, `docs/debug/lidarr.md`, `docs/debug/transmission.md`
