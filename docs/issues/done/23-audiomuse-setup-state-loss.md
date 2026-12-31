# Audiomuse setup-state loss — /setup redirect after the cutover rebuild

**Resolved** 2026-12-30. After the mixed-cluster rebuild of audiomuse's postgres
(issue 19), the app entered first-run setup mode: every `GET /` 302'd to
`/setup`. Root cause: the rebuild restored the data tables but not the two
config tables that gate the app's setup barrier.

### Cause

AMA's `auth_setup_barrier` (v3.9.0 `app_auth.py`) 302s to `/setup` unless
`setup_status()` sees **both** a default `music_servers` row with complete
creds **and** an admin row in `audiomuse_users` (`AUTH_ENABLED` defaults true).
The rebuild's CSV exports of exactly those two tables were 0-byte files (the
exports failed silently against the mixed cluster), and the corrupt DB's
`music_servers` copy had no rows either — only a `server_type='subsonic'` stub
inserted to satisfy FKs during the map re-imports. `/api/health` stayed 200
throughout because the barrier hard-exempts it — a false green that made the
recovery verification pass. Not caused by the image drift v3.6.4→v3.9.0 (setup
logic identical 3.8.x–3.9.0).

### Fix (2026-12-30 ~21:13 EST)

- `music_servers`: recovered the original Navidrome (default, `4c033589…`) and
  Jellyfin rows with full creds from the pristine VM-side pgdata
  (`/mnt/melon-old/var/lib/audiomuse/postgres`) via a scratch
  `postgres:15-alpine` container on a `cp -a` copy (crash recovery succeeded
  without `pg_resetwal`). Applied with UPDATE-in-place/INSERT-missing — no
  DELETE (map FKs are ON DELETE CASCADE), keeping the original server_ids so
  the re-imported `track_server_map`/`artist_server_map`/`chromaprint` rows
  stay valid.
- `audiomuse_users`: re-exported from `audiomusedb_corrupt` (still in the
  cluster) and imported the `daniel`/`admin` row (argon2id hash verifies on
  v3.9.0 — hasher unchanged).
- Restart flask + workers; verified `GET /` → 302 `/login`, `/api/setup` → 401.

### Verification

- post-state: Navidrome default + Jellyfin rows with original server_ids,
  `daniel`/`admin` present
- `GET /` via traefik: 302 → `/login` (was `/setup`)
- user login with the original password (hash format verified compatible;
  user confirmation of the login itself pending at filing time)

### Follow-ups

- [ ] `DROP DATABASE audiomusedb_corrupt` (closes the issue-19 cleanup item)
      and delete `/root/audiomuse-{servers,users}-recovered.csv` (contain creds)
- [ ] Pin the `audiomuse-ai` image tag in `generic/server/audiomuse.nix`
- [ ] Watch: `ivf_cell`/`analysis_exclusions`/`task_*` were never restored
      (empty exports); embedding/clap/lyrics live counts are ~2–8k below the
      CSVs (possible blob-reclaim pruning)

### References

- `docs/debug/audiomuse.md` (setup barrier / false-green health / restore gotchas)
- `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md`
- `docs/reports/2026-12-30-melon-mixed-cluster-recovery.md`
