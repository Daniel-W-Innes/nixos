# Immich pg_rewrite toast corruption — native postgres mixed-cluster casualty

**DONE 2026-12-30.** Outage resolved by the cluster swap; all follow-ups closed.
The immich traefik `healthCheck` is in the working tree pending commit + switch;
`/var/lib/postgresql/17.mixed-20261230` stays on melon as the preserved corrupt
copy until retirement (see below).
Full incident write-up: `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`.

### Problem

immich-server crash-looped 2026-12-29 15:59 EST → 2026-12-30 15:22 EST on its startup
migration introspection: `PostgresError 42703: column "schema_name" of relation
"vchordrq_sampled_queries" does not exist`. Root cause: **TOAST corruption in
`pg_rewrite`** (`pg_toast_2618`, `unexpected chunk size 618 (expected 1996)`) in
the native postgres cluster (`/var/lib/postgresql/17`, DBs `immich` + `dawarich`) —
the fourth member of the issue-19 mixed-cluster class, never checked by the
recovery pass. Resolved by swapping the cluster for the VM's clean-shutdown copy
from `/mnt/melon-old`; corrupt copy preserved at
`/var/lib/postgresql/17.mixed-20261230`. Loki's missing `wal/` (alloy dropped all
batches ~25 h) was fixed in the same session.

### Follow-ups

- [x] **Add a `healthCheck` to the immich traefik target** (`generic/server/traefik-targets.nix`:
      the immich entry carried only `enable/host/port`) — `traefik-backend-down` was
      structurally blind to immich; only uptime-kuma caught the outage (and kuma
      itself was down for the first 13 h of it). Added 2026-12-30:
      `path = "/api/server/ping"`, 10 s — verified the endpoint answers
      `{"res":"pong"}` on melon and the generated traefik dynamic config carries
      the check. Working tree; commit + switch pending.
- [x] **Delete `/var/lib/loki/wal.broken-20261229-155917` and `…-160239`** — the
      renames were the recovery pass's doing. Deleted 2026-12-30 (sudo on melon)
      after ingestion was re-verified healthy (live checkpoints advancing in
      `wal/`, ~6 k lines queryable in 15 min).
- [x] **Verify dawarich** — its DB (26 MB) rolled back to the VM-shutdown state
      (Dec 28 15:22 EST, the copied cluster's mtime) along with immich. Verified
      functioning 2026-12-30 16:30: web + sidekiq active, `/` and `/api/v1/*`
      returning 200s with clean DB queries, active browsing in the journal. The
      rollback window is Dec 28 15:22 → Dec 29 15:59 EST — worth a glance at the
      map; any points/imports from that window are gone.
- **Keep `/var/lib/postgresql/17.mixed-20261230`** until comfortable (post-GATE
      2.12 retention at least), then decide its fate. It is on the root drive,
      not the pool — the "never delete TrueNAS data" rule does not cover it, but
      no rush either way.
- [x] **Pin the module uids in the flake** (shared with issue 19's follow-up):
      `generic/server/uid-pins.nix` pins `immich.uid = 995` (live) plus every
      other config-created melon user nixpkgs doesn't fix. Committed `242ffd7`,
      deployed with the 2026-12-30 16:14 switch, verified against live
      `/etc/passwd`.
- [x] (Optional) Post-recovery smoke-check added to `docs/debug/postgres.md`:
      `pg_controldata` + `SELECT pg_get_viewdef(...)` per database after any
      cutover/recovery touching the cluster — this class was invisible until a
      service happened to re-run migrations.

### References

- `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`
- `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md` (class + swap pattern)
- `docs/debug/postgres.md` (decoder)
- `docs/melon-bare-metal-plan.md` (execution log)
