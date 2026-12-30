# Post-cutover monitor triage — Readarr 503, Stalwart 404

**Open.** Opened 2026-12-30. After the 2026-12-30 10:16 EST uptime-kuma
recovery, a sweep of monitor state found several failing monitors; most
self-recovered during the day. This issue tracks the two that did not, plus the
gitea-runner note.

### Current state (2026-12-30 15:33 EST, `monitor_status{job="uptime-kuma"}`)

Still failing:

| Monitor | Signal | Notes |
|---|---|---|
| #18 Readarr | 503 on `https://readarr.lc.brotherwolf.ca/ping` | **`traefik-backend-down` alert firing for `readarr@file` since 2026-12-29 20:42Z** — traefik's healthcheck says the backend is down, so this is real, not a monitor artifact. radarr/sonarr/prowlarr are fine. |
| #39 Stalwart | 404 on `https://stalwart.lc.brotherwolf.ca/healthz/live` | 404 (not 5xx) suggests the app is up but the endpoint path is wrong for stalwart 1.x — likely a monitor-config fix, not an outage. Check what the 1.x health path is. |
| #20 Pumpkin | EHOSTUNREACH | Expected — pumpkin is dark post-cutover; retire at plan step 3.1. |
| #30 Arr (group) | red | Follows Readarr. |

Recovered on their own during 2026-12-30 (were failing at 10:17 EST, green by
15:33): #13 Forgejo Server, #28 Bookorbit, #34 Forgejo Runner, #32 Media
(cleared when immich came back), #35 Forgejo group.

### gitea-runner note

`gitea-runner-melon.service` had a restart loop 2026-12-29 20:55–21:01 EST
(exit 1, ~2.4 s cycle, restart counters 30557–30565 — the counter is historic,
the loop was ~6 min). Monitor #34 is green now; confirm the unit's NRestarts
stopped climbing before closing this.

### Triage steps

- [ ] **Readarr**: check `readarr.service` state + journal on melon; traefik's
      backend healthcheck for `readarr@file` (what URL does it probe — the arr
      targets carry `/ping` healthchecks per `traefik-targets.nix`). Likely the
      service is up but stuck (migration/DB), or the healthcheck path/port
      changed.
- [ ] **Stalwart**: confirm the app is up (`stalwart.service` or container) and
      find the correct healthz path for stalwart 1.x; update the monitor URL in
      uptime-kuma (state DB, not the flake).
- [ ] **Pumpkin**: leave until 3.1 retires it.
- [ ] **gitea-runner-melon**: verify no current restart loop.

### References

- `docs/debug/known-noise.md` (grafana/lidarr/prowlarr/gotify traefik health-check
  flapping is the noise class — Readarr's is distinct: the alert is firing with
  a steady backend-down state)
- `docs/melon-bare-metal-plan.md` step 3.1 (monitor retirement)
- `docs/reports/2026-12-30-melon-mixed-cluster-recovery.md` (the recovery this
  triage follows)
