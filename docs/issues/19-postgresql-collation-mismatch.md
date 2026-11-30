# postgresql-setup fails on template1 collation mismatch — 2026-11-29

**Open.** The 2026-11-29 tandoor switch failed `postgresql-setup.service`, which dependency-failed `postgresql.target` and left `tandoor-recipes` unstarted. Fixed manually the same evening; the remaining connect-warning cleanup is tracked below.

### Problem

The host postgres cluster was initialized under a glibc whose default collation was version 2.40; the 2026-11-22 flake update (first journal sighting of the warning) bumped the OS to 2.42. PostgreSQL 16+ makes a stale recorded collation version in the template an ERROR on `CREATE DATABASE`, so the first `ensureDatabases` entry to land after the bump — `tandoor_recipes` in `generic/server/tandoor.nix` — made postgresql-setup's `createdb` fail:

```
ERROR:  template database "template1" has a collation version mismatch
DETAIL:  The template database was created using collation version 2.40, but the operating system provides version 2.42.
```

Existing databases kept working — they only log a WARNING on connect (the every-~20s postgres_exporter connections to postgres/immich/dawarich make this look like a flood). `postgresql.target` has `Requires=postgresql-setup.service postgresql.service`, so the failed oneshot took the target down and every service requiring it dependency-failed; `postgresql.service` itself stayed up throughout.

Signature: `journalctl -b -u postgresql-setup` ends in the ERROR above; `systemctl status postgresql.target` shows `Job postgresql.target/start failed with result 'dependency'`.

### Fix (applied 2026-11-29)

1. `sudo -u postgres psql -c 'ALTER DATABASE template1 REFRESH COLLATION VERSION;'` — template1 is empty, so REFRESH without REINDEX is safe there.
2. `systemctl restart postgresql-setup` — the script is idempotent; this run created the tandoor_recipes db + role.
3. `systemctl start postgresql.target && systemctl start tandoor-recipes`.

No config change was needed — any `ensureDatabases` entry would have hit this. Expect a repeat only when a future glibc collation bump coincides with a new database.

### Also

- The first `tandoor-recipes` start after the fix timed out: the initial Django migration set (11 apps) exceeds the module's default `TimeoutStartSec=90s`, so the `systemctl start` job failed — but `Restart=` re-ran it, migrations were a no-op the second time, and the unit was active ~3 min later. `Result=success`, gunicorn on 127.0.0.1:8043. Leave it alone; only chase it if the retry ever doesn't recover.
- Direct loopback curls return 400 `DisallowedHost` — correct: `ALLOWED_HOSTS` is pinned to `tandoor.lc.brotherwolf.ca`, so only traefik-routed requests are accepted.

### To do

- [ ] Silence the remaining connect warnings properly: `REINDEX DATABASE <db>` then `ALTER DATABASE <db> REFRESH COLLATION VERSION` for postgres, immich, dawarich (the full sequence — REFRESH alone on databases with real objects risks wrong collation behavior on existing indexes). Maintenance window: REINDEX takes locks. Or accept the noise.

### References

- `docs/debug.md` (topic-table trigger row)
- Fix log: `/tmp/fix-pg-collation.log` on melon (2026-11-29)
