# Lidarr OsPath poison torrent — literal backslash in a torrent/magnet name blocks the whole download-client sync

**DONE 2026-12-30.** Operational recovery done 2026-11-25; the true fix (local
`OsPath.DetectPathKind` patch in `generic/server/arr.nix` + `lidarr-os-path.patch`)
is in the working tree, pending commit + switch on melon. Class open upstream:
[Lidarr#4293](https://github.com/Lidarr/Lidarr/issues/4293) (open since 2023).
2026-11-25 incident: `docs/reports/2026-11-25-lidarr-poison-torrent.md`.

### Problem

Any Transmission torrent whose name contains a literal `\` makes Lidarr's `OsPath.DetectPathKind` classify the name as a Windows path; combining it with the POSIX download dir in `TransmissionBase.GetItems()` (`outputPath + torrent.Name.Replace(":", "_")` — colons only) throws `Cannot combine OsPaths of different platforms` at `OsPath.cs:316`. With no per-torrent try/catch, one poisoned name aborts the entire `GetItems()` enumeration, so every `DownloadMonitoringService` poll fails and the health check reports "Unable to communicate with <client>." — while Transmission itself is fine. Upstream: [Lidarr#4293](https://github.com/Lidarr/Lidarr/issues/4293), corroborated by Radarr#11244; the buggy `DetectPathKind` and colon-only sanitization are still in latest stable 3.1.6.5079 and `develop` — upgrading is not a fix.

The 2026-11-25 instance: an ExtraTorrent.st magnet's `dn` carried the uploader's escaped apostrophe (`Waitin%5C%27`), poisoning every poll from 13:53:39 EST until the torrents (ids 4181, 4185 — the second masked because enumeration aborts at the first) were removed at ~21:15 EST.

### Fix

- Local patch (working tree, pending commit + switch): `generic/server/lidarr-os-path.patch`,
  applied via `services.lidarr.package` in `generic/server/arr.nix`. One line in
  `OsPath.DetectPathKind` — `path.Contains('\\')` → `path.StartsWith(@"\\")` — so a
  bare backslash (a legal filename character on Linux) no longer implies a Windows
  path; drive-letter and UNC detection remain. The five bare-backslash rows in
  `OsPathFixture.should_auto_detect_kind` are reclassified `Windows` → `Unknown`,
  and `should_combine_path` gains a regression row with the exact poison name
  (Unix dir + backslash name must combine without throwing — full suite runs in
  the build via `doCheck`). Upstream-PR-worthy; the fixture change is the honest
  mirror of the behavior change.
- Prevention release profile "Must Not Contain" `\` — **dropped**: redundant with
  the patch, and it was always imperfect (indexer titles do not always match the
  magnet `dn`).
- Removed both poisoned torrents via RPC 2026-11-25 (~21:15 EST); verified zero new
  OsPath exceptions. Root rename was impossible — both were metadata-less magnets
  (no file tree; `--rename` → Invalid argument).

### Residual

A backslash-named grab still won't auto-import: its name mangles during the Unix
combine (`FixSlashes` turns the `\` into `/` in the parsed `OutputPath`, while the
on-disk directory keeps the literal `\`), so import matching misses — but the
class-level outage (one bad name blocking the whole sync) is gone. On the next
"Unable to communicate" symptom, check first with `transmission-remote -l | grep -F '\'`
(decoder in `docs/debug/lidarr.md`).

### References

- `docs/reports/2026-11-25-lidarr-poison-torrent.md`
- `docs/debug/lidarr.md`
- https://github.com/Lidarr/Lidarr/issues/4293
- https://github.com/Radarr/Radarr/issues/11244
