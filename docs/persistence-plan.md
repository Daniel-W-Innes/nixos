# Move melon to nix-community/preservation with `/persist` on NFS (pumpkin)

Status: planned, not yet implemented (2026-12-20).

## Context

melon's single 500 GiB virtio disk is the binding constraint (planned LOOM needs ~205 GiB more; `docs/loom-plan.md:18`). This change moves melon's non-volatile service state to an NFS export on the pumpkin NAS and manages it declaratively with [nix-community/preservation](https://github.com/nix-community/preservation) (`preserveAt."/persist"` → bind mounts + tmpfiles). The root fs stays writable ext4-on-LUKS — this is **not** full impermanence.

**Decisions (confirmed with the operator):**
1. **NFS** (not SMB) — one mount, real unix ownership across melon's ~15 service users.
2. **Databases stay local** (postgres/mariadb/redis/meilisearch/loki + sqlite apps: grafana, gotify, uptime-kuma, navidrome, influxdb2, jellyfin, mixarr).
3. **Fail closed**: NAS unreachable at boot → `emergency.target` (no silent empty-state divergence).
4. Identity files (`/etc/ssh` host keys — agenix depends on them, `/etc/machine-id`, `/var/lib/nixos`), `/home/daniel`, journal, podman store (overlayfs) stay local. No `inInitrd` entries (impossible with a network store).
5. Everything kept off `/persist` is inventoried as a **single programmatic list** with build-time and boot-time enforcement.

**Core engineering problem:** preservation's generated ordering assumes a local store (`preservation.target Before=sysinit.target`; bind mounts `Before=systemd-tmpfiles-setup.service`), while an NFS mount is only available after `network-online.target`/`remote-fs.target` (NetworkManager-wait-online requires `sysinit.target`). Combining them verbatim is a boot ordering cycle. The fix restructures the preservation stage into the `remote-fs → multi-user` window and re-emits the generated bind-mount units without the early-boot edge.

## Design overview

- `fileSystems."/persist"` = NFSv4.1 from `pumpkin.lc.brotherwolf.ca:/srv/nfs/melon-persist` (`soft,timeo=150,retrans=2,noatime,x-systemd.mount-timeout=30`).
- `preservation.target` re-ordered: `Before=/WantedBy=multi-user.target` (mkForce), `After=remote-fs.target`.
- The generated bind-mount units (`var-lib-forgejo.mount`, `var-lib-prometheus2.mount`, …) get their unit text re-emitted with `Before=systemd-tmpfiles-setup.service` dropped and explicit `Requires=persist.mount`/`After=persist.mount` (belt-and-braces over systemd's implicit bind-source dependency).
- `persist-ready.service` (oneshot, `WantedBy/Before=multi-user.target`, `After=preservation.target`): verifies `/persist` is a real `nfs` mount, every moved dir is a bind mount of fstype nfs, **every keepLocal path resolves to ext4 (the local root)**, then re-runs `systemd-tmpfiles --create /etc/tmpfiles.d/preservation.conf` (the early sysinit run only touched the local underlay). On failure: `OnFailure=emergency.target` + `OnFailureJobMode=isolate` (fail-closed).
- Every consumer of a moved dir gets `After=persist-ready.service` + `Requisite=` (long-running units; `Requires=` would propagate restarts when persist-ready's definition changes at switch time). Timer-triggered `forgejo-dump.service` uses `Requires=` so a timer firing mid-boot pulls the check in.
- forgejo's container postgres dir moves out of the now-mounted `stateDir` to `/var/lib/forgejo-db/postgres` (a bind mount over `/var/lib/forgejo` would otherwise shadow the live DB).
- VM tests: persistence module disabled in `tests/vm-test-module.nix` (VMs can't reach the NFS export; state-mode 9p `/var/lib` must not be shadowed).

## Files to change

### 1. `flake.nix`
- `inputs`: add `preservation.url = "github:nix-community/preservation";` (its flake has no inputs → nothing to `follows`).
- Destructure `preservation` in `outputs` args (after `lidarr-mcp`); add `preservation.nixosModules.default` to `sharedModules` (L83–103) — inert on onion/cucamelon (`preservation.enable` stays false).
- Run `nix flake update preservation` (lockfile; the daily update workflow will keep bumping it — preservation targets nixos-unstable, CI builds catch breakage).

### 2. `generic/server/persistence.nix` (new) — the whole module

Imported via `generic/server/all.nix`. Structure:

```nix
# options
services.persistence = {
  enable;           # true (server-only module)
  failClosed;       # default true → OnFailure=emergency.target + OnFailureJobMode=isolate
  persistDevice;    # default "pumpkin.lc.brotherwolf.ca:/srv/nfs/melon-persist"
  mountOptions;     # default [ "nfsvers=4.1" "soft" "timeo=150" "retrans=2" "noatime" "x-systemd.mount-timeout=30" ]
  keepLocal;        # listOf str — THE programmatic inventory (below), queryable:
                    #   nix eval --json .#nixosConfigurations.melon.config.services.persistence.keepLocal
};
```

```nix
# moved dirs (each: relative directory under /persist, owner/group/mode, consumer units)
movedDirs = optionals forgejo.enable  [ { directory="var/lib/forgejo";          user=forgejo.user;  group=forgejo.group;  mode="0750"; units=[forgejo.service forgejo-secrets.service forgejo-dump.service]; } ]
         ++ optionals prometheus.enable [ { directory="var/lib/prometheus2";    user="prometheus";  group="prometheus";   mode="0700"; units=[prometheus.service]; } ]
         ++ optionals dawarich.enable  [ { directory="var/lib/dawarich";        user="dawarich";    group="dawarich";     mode="0750"; units=[dawarich-init-credentials.service dawarich-web.service dawarich-sidekiq-all.service (+init-db when automaticMigrations)]; } ]
         ++ optionals immich.enable    [ { directory="var/lib/immich";          user=immich.user;   group=immich.group;   mode="0755"; units=[immich-server.service]; } ]
         ++ optionals bookorbit.enable [ { directory="var/lib/bookorbit/app";   user="media";       group="media";        mode="0770"; units=[podman-bookorbit-app.service]; } ]
         ++ optionals blunderbase      [ { directory="var/lib/blunderbase";     user="10001";       group="10001";        mode="0700"; units=[init-blunderbase-maia3.service podman-blunderbase.service]; } ]
         ++ optionals audiomuse (!workerOnly) (map (n: { directory="var/lib/audiomuse/${n}/plugins"; user="root"; group="root"; mode="0700"; units=[podman-audiomuse-${n}.service]; }) (["flask"] ++ workerNames));
```

**The keep-local inventory** (single source of truth — `services.persistence.keepLocal`):

```nix
# databases (decision 2)
"/var/lib/forgejo-db"                # forgejo container postgres (new home)
"/var/lib/audiomuse/postgres" "/var/lib/audiomuse/pg-ssl"
"/var/lib/bookorbit/postgres"
"/var/lib/postgresql"                # dawarich + immich host clusters
"/var/lib/redis-dawarich" "/var/lib/redis-immich" "/var/lib/redis-searx"   # verify exact dir names
"/var/lib/uptime-kuma"               # mariadb + sqlite app state
"/var/lib/meilisearch" "/var/lib/loki" "/var/lib/tempo"
# sqlite / small app state
"/var/lib/grafana" "/var/lib/gotify" "/var/lib/influxdb2" "/var/lib/navidrome"
"/var/lib/jellyfin" "/var/lib/mixarr" "/var/lib/searx" "/var/cache/searx"
"/var/lib/prowlarr" "/var/lib/radarr" "/var/lib/sonarr" "/var/lib/readarr" "/var/lib/lidarr"
"/var/lib/transmission" "/var/lib/traefik" "/var/lib/pia-port-forward" "/var/lib/forgejo-runner"
"/var/lib/alloy"
# transient state under moved parents (must not be preserved)
"/var/lib/audiomuse/flask/temp-audio" "/var/lib/audiomuse/worker-1/temp-audio" "/var/lib/audiomuse/worker-2/temp-audio"
# identity / boot / machine-local (decisions 3–4)
"/etc/ssh" "/etc/machine-id" "/var/lib/nixos" "/var/lib/systemd" "/var/lib/NetworkManager"
"/var/lib/nftables" "/var/lib/private" "/var/lib/machines" "/var/lib/containers"
"/var/lib/swapfile" "/var/log/journal" "/home/daniel"
```

Enforcement of the inventory:
- **Build-time** `assertions`: no `keepLocal` path is a prefix-descendant of any moved dir and vice versa (catches the forgejo-shadowing bug class at eval time); assert every moved dir's parent chain doesn't collide either.
- **Boot-time** in `persist-ready`: for each keepLocal path, `findmnt -n -o FSTYPE --target <path>` must be `ext4` (nearest-ancestor resolution catches shadowing even when the path doesn't exist yet); nfs/nfs4 → fail → emergency.
- **Docs**: this file lists moved/keep tables + the `nix eval` query as the programmatic interface.

Main config blocks:

```nix
preservation = { enable = true; preserveAt."/persist" = { directories = map (d: { inherit (d) directory user group mode; }) movedDirs; }; };

fileSystems."/persist" = { device = cfg.persistDevice; fsType = "nfs"; options = cfg.mountOptions; };
# (nixpkgs tasks/filesystems.nix auto-activates the NFS client support when an nfs fileSystems entry exists)

systemd.targets.preservation = {
  before = lib.mkForce [ "multi-user.target" ];
  wantedBy = lib.mkForce [ "multi-user.target" ];
  after = [ "remote-fs.target" ];
};

# Re-emit exactly the preservation bind-mount units (names like var-lib-forgejo.mount,
# var-lib-bookorbit\x2dapp.mount — filter config.systemd.mounts by m.where ∈ movedPaths):
systemd.units.<m.name>.text = lib.mkForce ''
  [Unit]
  Description=Preservation bind mount for ${m.where}
  DefaultDependencies=no
  Conflicts=umount.target
  After=persist.mount
  Requires=persist.mount
  Before=preservation.target
  [Mount]
  What=${m.what}
  Where=${m.where}
  Options=${m.options}
  [Install]
  WantedBy=preservation.target
'';
# (wantedBy symlinks still come from preservation's systemd.mounts attrs)

systemd.services.persist-ready = {
  description = "Verify NFS /persist, bind mounts, and the keep-local inventory";
  wantedBy = [ "multi-user.target" ]; before = [ "multi-user.target" ];
  after = [ "preservation.target" "remote-fs.target" ];
  onFailure = lib.mkIf cfg.failClosed [ "emergency.target" ];
  unitConfig = lib.mkIf cfg.failClosed { OnFailureJobMode = "isolate"; };
  serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 90;
                    ExecStart = lib.getExe persistReady; };
};
# persistReady (writeShellApplication; systemd+util-linux+coreutils on PATH):
#   mountpoint -q /persist; findmnt fstype ∈ {nfs,nfs4}
#   stat /persist (round-trip on the soft mount)
#   per movedDir: mountpoint -q <dir>; findmnt fstype ∈ {nfs,nfs4}
#   per keepLocal path: findmnt -n -o FSTYPE --target <path> == ext4, else fail
#   systemd-tmpfiles --create /etc/tmpfiles.d/preservation.conf

# Consumers: After=persist-ready.service for all movedDirs' units;
# Requisite=persist-ready.service (long-running) / Requires= (forgejo-dump.service, timer-triggered).
```

Notes: do **not** `Requires=` the long-running consumers (restarting persist-ready at switch would restart them; `podman-*` with `Restart=on-failure` wouldn't come back). persist-ready must not `Requires=` the mounts itself — it must *check* them so `OnFailure` fires.

### 3. `generic/server/all.nix`
Add `./persistence.nix` to imports.

### 4. `generic/server/forgejo.nix` (DB dir restructure)
- tmpfiles (`:33–34`): `d /var/lib/forgejo-db 0700 root root -`, `d /var/lib/forgejo-db/postgres 0700 70 70 -`, `Z /var/lib/forgejo-db/postgres - 70 70 - -` (also removes the existing tmpfiles unsafe-path warning on the old Z rule).
- container volume (`:45`): `/var/lib/forgejo-db/postgres:/var/lib/postgresql/data`.
- Update `docs/debug/forgejo.md` line for the new path.

### 5. `tests/vm-test.nix`
Two `/var/lib/forgejo/postgres/PG_VERSION` occurrences → `/var/lib/forgejo-db/postgres/PG_VERSION` (state-mode runs are only valid after the host-side DB move).

### 6. `tests/vm-test-module.nix`
Add `options` to args; `services.persistence.enable = lib.mkIf (options.services ? persistence) (lib.mkForce false);` — VMs can't reach the export; state mode's 9p+overlay `/var/lib` must not be shadowed. (`noauto`/`automount` alone wouldn't help: preservation passes options to mount(8) and the bind mounts would still shadow.)

### 7. `docs/persistence.md` (new, post-deploy)
Moved/keep tables (keep = the `keepLocal` option), the `nix eval` query, boot-ordering notes, rollback pointer, and the prometheus pivot note (below).

## Pumpkin-side setup (flake-unmanaged; operator runs this)

1. `mkdir -p /srv/nfs/melon-persist` (chown root:root, 0755); size for prometheus retention.
2. Export (melon's LAN IP, `/32`): `/srv/nfs/melon-persist <MELON_IP>/32(rw,sync,no_subtree_check,no_root_squash,fsid=100)` — `no_root_squash` is **required** (tmpfiles chown + root-owned dirs); pick a free `fsid`; `sync` for durability (cost: write latency — see risks).
3. `exportfs -rav`; enable nfs-server; verify `cat /sys/module/nfsd/parameters/nfs4_disable_idmapping` = `Y` (numeric uids untouched; if N, set via modprobe.d and restart).
4. Firewall: allow TCP 2049 from melon only (NFSv4.1 needs no rpcbind/mountd ports).
5. Manual mount test from melon (before any config change): `mount -t nfs4 -o nfsvers=4.1,soft,timeo=150,retrans=2,noatime pumpkin.lc.brotherwolf.ca:/srv/nfs/melon-persist /mnt/persist-copy`, then `touch` + `chown forgejo:forgejo` and confirm numeric uid passthrough via `stat -c '%u:%g'`.

## Migration runbook

- **Phase 0 — pre-flight** (melon, read-only): record live uid/gid/mode of every moved dir (`id forgejo dawarich immich`…), `du -sh` each, `getfacl/getfattr` (decides rsync `-A -X`), scan `/var/lib/blunderbase` for sqlite (if DB-ish → drop it from `movedDirs`), `getent hosts pumpkin...` (or pin via `networking.hosts` in `hosts/melon/configuration.nix`).
- **Phase 1 — repo**: apply sections 1–7; `nix flake update preservation`; `nix build .#checks.x86_64-linux.melon-vm-test .#checks.x86_64-linux.onion-vm-test`; build melon toplevel and **inspect the generated units** (`$out/etc/systemd/system/`): `persist.mount`, `var-lib-*.mount` (After/Requires persist.mount, no tmpfiles-setup), `persist-ready.service`, `preservation.target` (no sysinit), consumer `Require/After` lines, `/etc/tmpfiles.d/preservation.conf`.
- **Phase 2 — pumpkin**: export + firewall + manual mount test (above).
- **Phase 3 — install for next boot only**: on melon `git pull && sudo nixos-rebuild boot --flake .#melon` (never `switch` for this generation — new mount units aren't brought up by switch, and a persist-ready restart mid-switch with the NAS down would isolate to emergency).
- **Phase 4 — quiesce**: stop forgejo(+db), dawarich, immich, bookorbit-app, blunderbase, audiomuse flask/workers, prometheus.
- **Phase 5 — forgejo DB move**: `install -d -m0700 /var/lib/forgejo-db; mv /var/lib/forgejo/postgres /var/lib/forgejo-db/postgres; chown -R 70:70 …`.
- **Phase 6 — populate export**: `mkdir -p /persist; mount -t nfs4 … /persist`; `install -d` each `/persist/var/lib/<dir>` with its exact owner/mode from the moved table; `rsync -aHAX --numeric-ids <src>/ /persist/var/lib/<src>/` per dir (drop `-X -A` if unsupported); dry-run re-verify each; `umount /persist`. **Do not delete the local underlay copies** (rollback source).
- **Phase 7 — reboot** into the new generation; run verification.
- **Rollback**: pre-reboot = unmount, move DB dir back, boot old gen. Post-reboot (no new writes) = move DB dir back, `nixos-rebuild boot --rollback`, reboot. Post-reboot (with new writes) = stop services, mount export to `/mnt/persist-copy`, rsync each dir back, move DB dir back, boot old gen. Full disable alternative: `services.persistence.enable = lib.mkForce false` + `boot` + reboot.

## Verification

- **CI/repo**: `nix flake check` (hooks incl. deadnix/statix on the new file); VM smoke tests green with persistence disabled (proves no dangling unit references in test mode); `nixos-rebuild build --flake .#melon`.
- **On melon after boot**: `findmnt -T /persist`; every moved dir is a bind mount of fstype nfs; `persist-ready.service` active; `systemctl --failed` empty; `ls -l /var/lib/forgejo-db/postgres/PG_VERSION`; forgejo serves existing repos; prometheus `/query` shows historical data; dawarich/immich/bookorbit/audiomuse end-to-end; `systemctl restart persist-ready.service` does **not** restart consumers (compare `ActiveEnterTimestamp`).
- **Inventory enforcement**: `nix eval --json .#nixosConfigurations.melon.config.services.persistence.keepLocal`; deliberately shadow a keepLocal path in a test eval → assertion fires; (runtime) `findmnt` drill optional.
- **Optional fail-closed drill** (console access required — isolate stops sshd; see risks): `systemctl stop persist.mount; systemctl restart persist-ready.service` → emergency.target; recover on console.
- **After the migration**: `melon-vm-test-state` / transition VM modes (host state now at new paths).

## Risks

1. **Soft-mount EIO**: a NAS outage → EIO (~15–45 s) instead of hung D-state processes; running services see write errors (prometheus WAL/compaction, forgejo pushes). Mitigated by keeping all DB/sqlite state local. Watch `prometheus_tsdb_wal_fsync_duration_seconds` + compaction time; **pivot if unacceptable = delete the prometheus entry from `movedDirs`** (one line; rsync back).
2. **emergency.target is console-only** (stops sshd/NetworkManager). Confirm melon console access and root/sulogin works (`passwd -S root`) before relying on it; recovery = fix pumpkin, `systemctl default` or reboot.
3. **uid drift**: NFS stores numeric ids; melon's dynamic uids are stable while `/var/lib/nixos` survives, but pin them (observed values) for forgejo/dawarich/immich/users touched by moved dirs (recommended pre-cutover; `media` 987 / `prometheus` 255 already static).
4. **`nixos-rebuild switch` tmpfiles walks**: nixpkgs forgejo `z` rules + blunderbase `Z` recursively chown over NFS at every switch → slower switches (potentially minutes). Acceptable; roll out persistence-module changes with `boot` + reboot, not `switch`.
5. **dawarich hardening vs NFS**: `PrivateUsers/PrivateMounts/ProtectSystem=strict` over an NFS bind mount is untested — verify at first start; fallback `PrivateUsers = mkForce false` on its units.
6. **Boot DNS**: resolving `pumpkin.lc.brotherwolf.ca` at boot is a new dependency → pin via `networking.hosts` or IP in `persistDevice`.
7. **preservation tracks main** (targets nixos-unstable; repo is 26.05): CI builds gate every update-PR; if it ever fails to evaluate on 26.05, pin the input in the update workflow or to a rev.
8. Verify at implementation (flagged, not confirmed): exact `systemd.units` mkForce text behavior for mount units; `Requisite=` merge semantics on melon's systemd version; blunderbase contents; redis dir names; live uid values.
