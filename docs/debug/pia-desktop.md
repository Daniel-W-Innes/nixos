# PIA on onion (desktop) — NetworkManager + tray

Added 2026-12-09. onion's PIA is **separate from melon's**: melon tunnels transmission through a vpn-confinement namespace (`docs/debug/transmission.md`); onion runs the same PIA account host-wide via NetworkManager, toggled from the nm-applet tray icon in the quickshell bar. Config: `generic/pia.nix` (system), `home/hypr.nix` (nm-applet user service).

## Layout

| Thing | Where |
|---|---|
| ovpn config (secret) | `/run/agenix/pia-vpn` (shared with melon; endpoints rotate — `docs/issues/18-pia-endpoint-rotation-tunnel-outage.md`) |
| username/password, two lines (secret) | `/run/agenix/pia-credentials` |
| NM profile (0600 root, has `[vpn-secrets]`) | `/etc/NetworkManager/system-connections/pia-vpn.nmconnection` |
| importer unit | `pia-nm-profile.service` (oneshot) |
| GUI | nm-applet user service (`graphical-session.target` via UWSM), quickshell `Tray.qml` renders it as a StatusNotifierItem |

## Behavior

- `pia-nm-profile.service` runs at boot and whenever the secrets change: the unit carries `X-PiaSecretsHash` (hash of the encrypted .age files), so regenerating a secret changes the unit definition and `switch-to-configuration` restarts it on the next switch. It deletes + re-imports the profile (`nmcli connection import type openvpn file /run/agenix/pia-vpn`), then injects credentials into the keyfile with awk (no secret agent on onion): `username` under `[vpn]` (a data item), `password` under `[vpn-secrets]` with `password-flags=0`, `autoconnect=false`, `ipv6.method=disabled`, then `nmcli connection reload` (the rewrite can miss NM's inotify watch during startup).
- Toggle: tray icon → VPN submenu → click `pia-vpn`. Nothing connects on its own.
- Known gaps (comments in `generic/pia.nix`): **no kill switch** (IPv6 of the physical link can leak around the tunnel; a dropped tunnel falls back to plain routing), and import drops ovpn options the NM plugin can't express (e.g. `tun-mtu` — the melon MTU history in `docs/debug/planned-fixes.md` applies if throughput stalls).

## Symptoms

- **No VPN entry in the tray menu** → `pia-nm-profile` failed: `systemctl status pia-nm-profile` + `journalctl -u pia-nm-profile`. First-run import needs the openvpn plugin loaded, which lands in the same switch — if NM started before the plugin existed, `systemctl restart pia-nm-profile`.
- **No tray icon at all** → nm-applet user unit: `systemctl --user status nm-applet` (needs `graphical-session.target`, i.e. UWSM session); restarting it re-registers with the bar.
- **Purple/black placeholder square instead of the icon** → quickshell's missing-icon pixmap (black + `0xd900d8` purple quadrants). Two failure layers, both verified 2026-12-09: (1) resolution — the SNI item only forwards an icon *name*, the bar resolves it against its own frozen XDG_DATA_DIRS, so the applet must be in `environment.systemPackages` (`home.packages` doesn't reach a running session: HM `-desktops` aggregates are per-generation store paths, `~/.nix-profile` is dangling on onion); (2) caching — the bar's Qt icon loader caches theme directory listings, so new icons still fail in the running bar: `WARN: Could not load icon "nm-device-wired" …` in `/run/user/1000/quickshell/by-id/*/log.log` until the bar restarts (`kill <pid>` + `hyprctl dispatch exec "quickshell --config main"`). Diagnose with a fresh process using the bar's env (`/proc/<pid>/environ`): if it loads there, it's the cache.
- **Connects but no traffic** → check `nmcli -f GENERAL.STATE,VPN connection show pia-vpn` and whether the tunnel device has a route (`ip route`). Stalled-throughput symptoms → MTU note above.
- **Connect fails: `BadArguments: property "username" invalid or not supported`** → username ended up under `[vpn-secrets]`; the plugin only accepts it as a `[vpn]` data item (fixed in the importer 2026-12-09 — only relevant for hand-edited profiles).
- **Profile vanished / wrong endpoints after a switch** → expected: every re-import reconnects nothing; reconnect manually. If it happens on *every* switch, the unit is being restarted spuriously.
- **Secrets were rotated and the profile is stale** → `sudo systemctl restart pia-nm-profile` (normally automatic via the hash key).
