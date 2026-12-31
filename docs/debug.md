# Debugging guide for AI sessions

Playbook for investigating incidents on this infra through the observability stack (mcp-grafana MCP). Written after the 2026-09-03 transmission outage, which took ~25 queries and 8 file parses — following the rules below would have taken ~10.

## Topic index

This file is the index — always read in full. Load a topic file only when the symptom or a lane matches its trigger: **one to three files per incident, never all of them.** Old citations of the form `docs/debug.md` §"<name>" resolve through the *Former heading* column below.

| Trigger — symptom or keyword | Topic file | Former heading |
|---|---|---|
| transmission hung/slow, torrents stalled, RPC timeouts, traefik 499/502, `pia`/`pia0`/`pia-port-forward`, path-MTU, CIFS metadata latency | `docs/debug/transmission.md` | "Transmission specifics that decode symptoms" |
| forgejo down/won't start, `forgejo-db`, postgres crash recovery, runner 503s, dependency-fail, `upholds`, `pg_filenode.map` EACCES, tmpfiles ownership | `docs/debug/forgejo.md` | "Forgejo specifics that decode symptoms" |
| audiomuse down/broken, `audiomuse-net`, instant mix empty, plugin 401, wizard connection refused, supervisord FATAL, `podman-audiomuse-*`, jellyfin instant mix, `name resolution` in containers, down after melon switch, Upholds cascade, worker `start-pre` hang, `PGCONNECT_TIMEOUT`, `pg_hba` rejects, mTLS/`verify-full`, redirect to `/setup`, `auth_setup_barrier`, false-green `/api/health`, `music_servers`, `audiomuse_users` | `docs/debug/audiomuse.md` | — |
| lidarr stuck on loading screen, arr UI hang, `/api/v1/artist` slow or 499, exportarr queue pagination, `database is locked` storms, import storm, `lidarr-search-drip` timeout, "Unable to communicate with" download client, `OsPath`/`different platforms`, backslash in torrent name | `docs/debug/lidarr.md` | — |
| journal labels missing/wrong, `unit` label, `init.scope`, `service_name` values, trimmed JSON fields | `docs/debug/journal.md` | "Journal data: live reality vs. repo intent" |
| "is this error real?", constant background errors, podman exporters, `[TTM]`, loki self-echoes, stuck `up=0` targets | `docs/debug/known-noise.md` | "Known noise — ignore, don't chase" |
| units failed after `nixos-rebuild switch`, same-second timeout cluster, container recreation | `docs/debug/switch-storms.md` | "Switch storms: units failed after `nixos-rebuild switch`" |
| LogQL, label discovery, `query_loki_stats`, oversized results, parse script | `docs/debug/loki.md` | "Loki playbook (mcp-grafana)" |
| PromQL, alert rules, `up`/`rate`/`count_over_time` baselines, node_exporter devices, openvpn status staleness signals, `activeAt` | `docs/debug/prometheus.md` | "Prometheus playbook (mcp-grafana)" |
| exporter green but data frozen, konnected, `entity_state_timestamp` missing/stale, `unknown event type`, `scrape_ok` dips, upstream SSE/API payload changed (`id` vs `name_id`), Influx bucket stopped receiving writes with zero failed writes | `docs/debug/schema-drift.md` | — |
| postgres crash recovery, `pg_controldata`, `pg_toast`/`chunk size` errors, immich `Migrations failed`/crash loop, `vchordrq`, mixed-cluster corruption + cluster swap, `DROP VIEW` dying on a torn rule, loki `wal/` missing / alloy dropping batches, `loki_distributor_bytes_received_total`, SQLite `database disk image is malformed` / `PRAGMA cache_size` fails / arr db corruption, SQLite split-brain `no such table` storm, frozen `db_model_totals` | `docs/debug/postgres.md` | — |
| open gaps, expected/pending failures, MTU permanence, broken exporters | `docs/debug/planned-fixes.md` | "Planned fixes (gaps future sessions should expect, not be surprised by)" |
| `pia-port-forward` failures, PIA PF API, forwarded port missing from transmission, `vpn-confinement-*` units, `pia0`/`vh-`/`vn-` interfaces | `docs/debug/transmission.md` | — |
| onion VPN won't connect/no tray icon, `pia-nm-profile`, nm-applet, `pia-vpn` NM connection, missing VPN menu entry | `docs/debug/pia-desktop.md` | — |
| how a session should go, worked walkthrough, 2026-09-03 timeline | `docs/debug/worked-example.md` | "Worked example (abridged)" |

The sections that stay here (old citations still resolve): **Topology cheat sheet** (hosts table), **Datasource UIDs**, **Time and anchors**, **Workflow rules**.

## Topology cheat sheet

| Host | Role | Notes |
|------|------|-------|
| `melon` | server | Observability stack (Prometheus, Grafana, Loki, Tempo, InfluxDB), traefik, arr stack + transmission, jellyfin, immich, forgejo, navidrome + AudioMuse-AI, mixarr |
| `onion` | desktop | This Claude session runs here; `mcp-grafana` MCP server runs here as an oci-container; one AudioMuse worker replica (worker-only role, pulls from melon's postgres over the LAN) |
| `cucamelon` | laptop | Often offline (its exporters show up=0) |
| `pumpkin` | NAS | SMB target for melon's `/mnt/media` (CIFS mount), copyparty |
| `radish` | UniFi controller | unpoller target (currently 401s) |

Symptom decoders for transmission, forgejo, and audiomuse live in the topic files above.

## Datasource UIDs (mcp-grafana)

| Datasource | UID |
|---|---|
| Prometheus (default) | `PBFA97CFB590B2093` |
| Loki | `P8E80F9AEF21F6940` |
| Tempo | `P214B5B846CF3925F` |
| InfluxDB | `P951FEA4DE68E13C5` |

## Time and anchors

- Loki timestamps are epoch-ns **UTC**. Journal `MESSAGE` fields (uptime-kuma, gotify, arr logs) carry **local time with offset** (`2026-11-03T21:56:58-05:00` — EST = UTC−5 in winter, EDT = UTC−4 in summer; DST switched 2026-11-01). Anchor all arithmetic to a MESSAGE timestamp you can see, not to `now` offsets.
- uptime-kuma journal lines (`|= "MONITOR"`) are the best incident timeline source: they record monitor state changes with local-time stamps and give you both onset and recovery.

## Workflow rules

1. **Baseline before believing.** Any suspicious signal (a new error class, a metric dip) gets one `count_over_time`/range query over ≥10 h before being treated as causal.
2. **Ruled-out list discipline.** For each hypothesis, write the single cheapest query that kills it (e.g. `min_over_time(up{...})` for LAN health; unit-restart check = `systemctl status` or kernel/unit logs). Don't re-litigate dead hypotheses.
3. **Shell access**: `ssh melon` works from onion and is **explicitly allowed** — as daniel, read-only: `journalctl` (wheel), `systemctl status/cat`, mounts, service dirs, `/proc`. Never sudo over ssh (needs an interactive tty). Observability-first still applies: ssh only for what mcp-grafana can't see (live unit definitions, local state, files).
   **When root is needed, make the user a script instead of a command list.** Write it to `/tmp` on the host via an ssh heredoc (`ssh melon 'bash -s' <<'EOF'`), have the user run one `sudo bash /tmp/<script>` (their tty, their password), and have the script tee its output to `/tmp` files you read back over ssh. One sudo per run beats one sudo per line — the 2026-09-19 pattern (debug runs with `--log-level=debug`, per-thread `/proc/<pid>/task/*/stack` captures, unit drop-ins) recovered transmission this way.
4. **zsh on onion**: `===` triggers a glob error — quote markers or use `---`. `python3` is absent — `nix-shell -p python3` (parse script: `docs/debug/loki.md`). `jq` is available.
5. The MCP tool may redact-looking `(removed)` in URLs/API keys it logs — don't rely on log lines for credentials.
