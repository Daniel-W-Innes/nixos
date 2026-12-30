# Immich pg_rewrite toast corruption — native postgres mixed-cluster casualty

**Open** (follow-ups only — the outage is resolved). Opened 2026-12-30.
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

- [ ] **Add a `healthCheck` to the immich traefik target** (`generic/server/traefik-targets.nix`:
      the immich entry carries only `enable/host/port`) — `traefik-backend-down` is
      structurally blind to immich today; only uptime-kuma caught the outage (and
      kuma itself was down for the first 13 h of it).
- [ ] **Delete `/var/lib/loki/wal.broken-20261229-155917` and `…-160239`** — ingestion
      verified healthy since 2026-12-30 15:20; the renames were the recovery pass's
      doing and are safe to remove now.
- [ ] **Verify dawarich** — its DB (26 MB) rolled back to the VM-shutdown state
      (Dec 28 15:22 EST, the copied cluster's mtime) along with immich; confirm
      it's functioning and nothing written in the lost window matters.
- [ ] **Keep `/var/lib/postgresql/17.mixed-20261230`** until comfortable (post-GATE
      2.12 retention at least), then the user decides its fate. It is on the root
      drive, not the pool — the "never delete TrueNAS data" rule does not cover it,
      but no rush either way.
- [ ] **Pin the module uids in the flake** (shared with issue 19's follow-up): the
      live immich uid is **995**, not the 979 the 2.9 chown used — the uid-shift
      storm shifted it; `uid-map` only pins module-pinned uids.
- [ ] (Optional) Add a postgres smoke-check to future cutover/recovery playbooks:
      `pg_controldata` + `SELECT pg_get_viewdef(...)` per database — this class was
      invisible until a service happened to re-run migrations.

### References

- `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`
- `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md` (class + swap pattern)
- `docs/debug/postgres.md` (decoder)
- `docs/melon-bare-metal-plan.md` (execution log)
