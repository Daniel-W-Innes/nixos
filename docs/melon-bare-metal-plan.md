# Melon bare-metal migration — actionable plan

Status: **Ready to execute** (research complete 2026-12-20). Checkboxes track progress.
Supersedes `docs/persistence-plan.md` (local ZFS datasets replace NFS-to-pumpkin).

**Owners**: items are tagged `user` (physical access, router, passphrases, commits),
`claude` (flake edits, docs), or `both`. Claude leaves diffs uncommitted — user commits.

**Gates**: steps marked ⛔ **GATE** require an explicit sign-off before continuing.

## Open inputs — fill these before starting (owner: user)

| # | Input | Needed at |
|---|---|---|
| I1 | Pool layout: drive count, vdev/raidz level, pool name | Phase 0 |
| I2 | ✓ Dell PowerEdge T430 (SN 1X3PT52); 5/8 3.5" bays used → 3 free for the new drive | Phase 0 |
| I3 | New OS drive: ✓ **ST2000NM0033** (Constellation ES.3, 2TB, 7200rpm, SATA 6Gb/s, CMR, enterprise) chosen over ST2000DL003 / WD1002FAEX — all three are SATA; SMART ✓ PASSED on onion (0 reallocated/pending/uncorrectable, 0 CRC, 19,458 POH, no ATA lock, 512n) — long self-test skipped by user; TrueNAS boot drive type (for BIOS rollback path) | Phase 1.7 |
| I4 | ✓ iDRAC (IPMI 2.0, KCS) — remote console + virtual media for the installer | Phase 2.3 |
| I5 | Melon VM root **LUKS passphrase** | Phase 2.10 |
| I6 | UPS attached to the box? which TrueNAS snapshot/scrub schedules to keep? | Phase 0 |
| I7 | ✓ radish = UDM Pro Max hardware (not on pumpkin) — unaffected; **unpoller stays in the flake** | Phase 1.6 |
| I8 | Rollback retention for the TrueNAS boot drive (suggest ≥ 2 weeks post sign-off) | Phase 3 |
| I9 | ✓ Keep: Personal datasets (Home/Documents/Pictures/Video/Music/Distribution/ISOs/Shares), ArchiveBox, HA backup; **no deletion at all** — decommissioned-app data stays for future Borg backup | Phase 3 |

## Recon findings (live on truenas, 2026-12-20)

Resolved: I1 ✓ — pool **`main`**: raidz1, 4× Seagate ST18000NM000J 16.4T, 78% used.
I6 ✓ — snapshot task: pool-wide daily (`auto-%Y-%m-%d_%H-%M`), 1-week lifetime; scrub:
Sundays 00:00 (threshold 35); SMART via cron: SHORT daily 00:00, LONG first Sunday 03:00;
UPS: mode MASTER, no driver configured (presumably nothing wired).

- SCALE hostid **`5cdd15a7`** → `networking.hostId = "5cdd15a7"` (no `-f` needed on import).
- Hardware: **Dell PowerEdge T430** (SN 1X3PT52), **iDRAC / IPMI 2.0 (KCS)** → remote
  console + virtual media + remote power for the cutover; 5/8 3.5" bays used → 3 free for
  the new OS drive; 2× onboard NICs (01:00.0/01:00.1).
- TrueNAS boot drive: 1TB WDC WD1003FZEX (`boot-pool` on sdb). New OS drive = an
  additional disk.
- Melon VM: id 7, **autostart=true**, DISK = zvol **`main/Storage/VMs/Melon-d6vpjk`**
  (500G; 1.25T used incl. daily snapshots), NIC on `br1` (MAC 00:a0:98:7a:f0:7a).
- Also present: stopped NIXOS VM (`NIXOS-httcdg` 256G zvol — old melon), stopped HAOS VM
  + HomeAssistant app datasets.
- TrueNAS apps: **tdarr + tdarr-node RUNNING**; ~30 stopped (incl. a unifi-controller app
  — a separate, decommissioned controller. **radish is the UDM Pro Max hardware**, not on
  pumpkin, unaffected — unpoller stays in the flake). Stores: `main/ix-applications`
  (old k3s), `main/ix-apps` (docker), `main/.ix-virt` (incus), `main/.system`.
- Share → ZFS source map (⚠ two are subdirectories, not datasets):

  | Mountpoint | ZFS source | Remap |
  |---|---|---|
  | `/mnt/media` | `main/Storage/Apps/Arr` → `media/` subdir | mountpoint + in-dataset mv |
  | `/mnt/immich` | `main/Storage/Apps/Immich/data` (dataset) | `zfs set mountpoint` |
  | `/mnt/references` | `main/Storage/Apps/Calibre` → `ReferencesV2/` subdir | mountpoint + in-dataset mv |
  | — | `Jellyfin_configs` share | melon never mounts it; ignore |

  All four mountpoints are `source=default` → rollback = `zfs inherit mountpoint`.
- `failmode=wait` already set (plan step 3.4 becomes verify-only). All `feature@` flags
  within zfs 2.4.4 (raidz_expansion, block_cloning, zstd, … enabled).
- Melon VM root-fs stragglers: `/mnt/archive-box` (4K, uid-911 leftover) — covered by an
  extra rsync of `/mnt` minus the three mountpoints.

## Global rules (never violate)

- **Never run `zpool upgrade`** on NixOS — kills the TrueNAS rollback path.
- **Never let the installer target a pool disk** — every disk is matched by serial
  against the Phase 0 topology record before any `parted`/`cryptsetup`/`mkfs`.
- **Never switch the melon VM to the cutover config** (CIFS entries removed) — only the
  Phase-1a commit is ever deployed to the VM.
- **Never delete TrueNAS data in this project** — decommissioning stops software, it does
  not remove data (the future Borg-backup transition is out of scope). In particular the
  VM zvol stays: it is what the TrueNAS rollback boots.

---

## Phase 0 — Recon & inventory (TrueNAS, read-only)

Owner: `both`. Run over SSH on TrueNAS; save **all** output to a scratch dir on the
workstation (outside the repo).

- [x] **0.1** Record identity + pool topology
  ```bash
  hostid                                   # → reuse as NixOS networking.hostId
  zpool list -v && zpool status
  zfs list -r -o name,mountpoint,canmount,acltype,aclmode,aclinherit,xattr,casesensitivity main
  zfs get -r mountpoint main             # record inherited vs local (rollback needs this)
  zpool get all main | grep -E 'feature@|failmode|autoexpand|multihost'
  ```
- [x] **0.2** Config backup (downloadable job → returns `[job_id, url]`)
  ```bash
  midclt call core.download config.save '[{"secretseed": true}]' config.tar
  curl -fsS -o config.tar '<url>'
  ```
- [x] **0.3** Enumerate shares, users, schedules, cron (SMART tests live in cron in 25.10), UPS
  ```bash
  midclt call sharing.smb.query
  midclt call user.query
  midclt call pool.snapshottask.query
  midclt call pool.scrub.query
  midclt call cronjob.query
  midclt call ups.config
  ```
- [x] **0.4** Locate the melon VM's disk + autostart (zvol **or** raw file — do not assume)
  ```bash
  midclt call vm.query
  midclt call vm.device.query              # DISK device → attributes.path
  zfs list -t volume -r main
  midclt call virt.instance.query          # legacy incus instances, if any
  midclt call virt.volume.query
  ```
- [x] **0.5** Record system-dataset + apps locations (Phase 3 cleanup targets)
  ```bash
  midclt call systemdataset.config
  midclt call docker.config
  midclt call pool.query
  ```
- [ ] **0.6** Fill open inputs I1–I6; build the **share → dataset** map from
  `sharing.smb.query[].path` (strip `/mnt/`, longest-prefix match against `zfs list` names).

**Verify**: config.tar contains `freenas-v1.db`; inventory doc holds: pool name/guid/
layout, hostid, VM id + disk path + size + autostart value, dataset→share map with
original properties, schedules, UPS mode, system/apps dataset names.
⛔ **GATE 0**: inventory doc complete and reviewed. **Rollback**: none (read-only).
0.6 done: hardware + console access recorded (PowerEdge T430, iDRAC).

## Phase 1 — Flake prep (melon still runs as VM)

### 1a — deploy to the VM (proves the zfs stack early)

Owner: `claude` (edits), `user` (deploy).

- [ ] **1.1** New `generic/server/zfs.nix`:
  `boot.supportedFilesystems = [ "zfs" ]`, `networking.hostId = "5cdd15a7"` (matches
  SCALE → import needs no `-f`), `services.zfs.autoScrub.enable = true` with
  `interval = "weekly"`, `pools = [ "main" ]` (matches TrueNAS), snapshots via
  `services.zfs.autoSnapshot` with `daily = 7` (matches TrueNAS's 1-week lifetime),
  `services.smartd` with SHORT daily + LONG first-Sunday (matches the TrueNAS cron jobs).
  (`services.zfs.trim` is on by default.) Import it where the other
  `generic/server/*.nix` are imported.
- [ ] **1.2** Build gates: `nix flake check` (known pre-existing deadnix/statix failures
  excepted), `nix build .#checks.x86_64-linux.melon-vm-test`, CI build
  (`nixos-rebuild build --flake .#melon`).
- [ ] **1.3** User: switch the VM to this commit; verify all services healthy
  (Prometheus targets up, no failed units) — proves the 2.4.4 module builds and loads.
  **Rollback**: revert commit + switch back.

### 1b — prepare, never deploy to the VM

Owner: `both`.

- [ ] **1.4** Generate the new host key (workstation):
  `ssh-keygen -t ed25519 -f melon-bare -N '' -C 'melon-bare-metal'`. Add the **public**
  key to `secrets/secrets.nix` `systems`, **keeping the old VM key**; rekey:
  `AGENIX_RULES=secrets/secrets.nix nix run github:ryantm/agenix#agenix -- -r`.
  **Verify**: `agenix -c` lists the new key; re-activate the VM — `/run/agenix/*` still
  provision (VM decrypts with its own key).
- [ ] **1.5** Cutover edits on a separate commit/branch (**never switched onto the VM**):
  remove the 4 CIFS `fileSystems` entries (`arr.nix`, `immich.nix`, `calibre.nix`,
  `bookorbit.nix` — also fixes the duplicated `/mnt/references`), drop
  `pumpkin-smb-credentials` + `cifs` from `supportedFilesystems` (keep `media` 990/987),
  remove copyparty exporter + pumpkin smokeping/iPerf3 probes (unpoller **stays** —
  radish is the UDM Pro Max, unaffected), add
  `boot.zfs.extraPools = [ "main" ]` **commented out** (uncomment at 2.11).
  **Verify**: `nix flake check` + `nixos-rebuild build` (build only).
- [ ] **1.6** User: physically install the new OS drive (leave it unassigned in TrueNAS).

## Phase 2 — Cutover (one-shot; master rollback = boot the TrueNAS drive)

Owner: `user` executes, `claude` assists. Preconditions: GATE 0 passed, Phase 1 done,
reservation-ready router, VM root LUKS passphrase at hand (I5). The **workstation
(onion) stays up and reachable for the duration** — it is the repo source (2.5), the
iDRAC virtual-media host, and the shell for all of Phase 2's commands.

- [ ] **2.1** Stop the VM + disable autostart: `midclt call vm.update <id> '{"autostart":
  false}'` (record the old value), stop it, confirm `status: STOPPED`. Re-run the 0.2
  config backup (final state). *Rollback: restart the VM — nothing else changed.*
- [ ] **2.2** Shut down TrueNAS (`poweroff`; do **not** export the pool — `-f`/hostid
  covers import). **Verify** the box is off. *Rollback: power back on — TrueNAS resumes.*
- [ ] **2.3** Boot the NixOS installer via **iDRAC virtual media** (I4). Identify the new drive **by serial**
  (`ls -l /dev/disk/by-id`) and cross-check every other disk against the 0.1 topology.
  Note the NIC MAC (`ip link`) → user adds the router DHCP reservation (MAC →
  `10.8.8.140`) **on radish** (the UDM Pro Max's Network app — not the decommissioned
  TrueNAS controller; router lease-DNS `melon` then tracks the new MAC automatically).
  **Verify**: pool disks + new drive unambiguous; reservation live.
- [ ] **2.4** Partition + LUKS the new drive (GPT, ESP 1 GiB, LUKS-ext4 root):
  ```bash
  parted -s /dev/disk/by-id/<newdrive> mklabel gpt
  parted -s /dev/disk/by-id/<newdrive> mkpart ESP fat32 1MiB 1GiB
  parted -s /dev/disk/by-id/<newdrive> set 1 esp on
  parted -s /dev/disk/by-id/<newdrive> mkpart root 1GiB 100%
  cryptsetup luksFormat /dev/disk/by-id/<newdrive>-part2     # new passphrase (user's)
  cryptsetup open /dev/disk/by-id/<newdrive>-part2 cryptroot
  mkfs.vfat -F 32 /dev/disk/by-id/<newdrive>-part1
  mkfs.ext4 /dev/mapper/cryptroot
  mount /dev/mapper/cryptroot /mnt && mkdir /mnt/boot
  mount /dev/disk/by-id/<newdrive>-part1 /mnt/boot
  ```
  **Verify**: `lsblk` matches the intended layout; pool disks untouched.
  *Rollback: reboot into TrueNAS — nothing else was written.*
- [ ] **2.5** Prepare the flake — run from the **workstation** (the installer's sshd
  accepts root with no password, so push rather than pull — no workstation auth to
  invent): `rsync -a /home/daniel/repos/nixos/ root@10.8.8.140:/tmp/repo/`. Keep
  `.git`: a plain-path flake includes untracked files (the hide-untracked trap is
  `git+file:` paths only), and the history lets melon's git-based deploy flow survive.
  Generate hardware data: `nixos-generate-config --root /mnt` (edit to the
  LUKS/ESP layout), then
  `nix run --option experimental-features 'nix-command flakes'
  github:NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277#nixos-facter -- -o
  facter.json` → copy into `/tmp/repo/hosts/melon/`. Pre-seed the host key (**required**:
  agenix decrypts at first boot before sshd-keygen runs):
  ```bash
  mkdir -p /mnt/etc/ssh && chmod 755 /mnt/etc/ssh
  install -m 0600 melon-bare     /mnt/etc/ssh/ssh_host_ed25519_key
  install -m 0644 melon-bare.pub /mnt/etc/ssh/ssh_host_ed25519_key.pub
  ```
  **Verify**: facter.json shows real hardware; key perms correct.
  **Mid-cutover config fixes**: git.lc.brotherwolf.ca **is** melon, so it is offline
  from 2.2 until first boot — the normal edit→push→pull loop cannot run mid-cutover.
  If a config fix is needed while melon is down: rsync the workstation working tree
  over (2.5 pattern), or pull from the GitHub mirror
  `github.com/Daniel-W-Innes/nixos` (make sure it's pushed up to date **before**
  2.2). After cutover the normal flow resumes unchanged — same IP, forgejo data
  lifted with `/var/lib/forgejo`.
- [ ] **2.6** Install: `nixos-install --flake /tmp/repo#melon --no-root-passwd`.
  **Verify**: completes; bootloader on the new ESP. *Rollback: reboot → TrueNAS.*
- [ ] **2.7** First boot into **rescue** (stops services racing the mounts): at the
  systemd-boot menu press `e`, append `systemd.unit=rescue.target` (needs console — I4).
  **Verify**: boot OK; `ip addr` shows `10.8.8.140` (reservation worked). The host
  key is new — accept the fingerprint once on the workstation for future `ssh melon`.
  *Rollback: power off → boot TrueNAS → start VM by hand.*
- [ ] **2.8** Import the pool + baseline snapshots (all in rescue):
  ```bash
  zpool import                       # succeeds without -f if hostId matches SCALE's
  zpool import -f -N main          # -f fallback; -N = import without mounting
  zpool status                       # ONLINE, no errors
  zpool scrub main                 # integrity check before any change
  zfs snapshot -r main@migration-pre
  ```
  **Verify**: scrub completes clean (`zpool status` after).
- [ ] **2.9** Remap datasets (**no renames during cutover** — keeps rollback simple).
  ACL change — **test on a clone first**:
  ```bash
  zfs snapshot main/Storage/Apps/Arr@pre-acl-change        # + Calibre, Immich/data
  zfs clone main/Storage/Apps/Arr@pre-acl-change main/acl-test
  zfs set acltype=posix aclmode=discard aclinherit=discard main/acl-test
  # chown/chmod a few files on the clone, read them back → then:
  zfs destroy main/acl-test
  ```
  Then (pool imported with `-N`, nothing mounted yet — clean):
  ```bash
  # Immich — real dataset, one-liner:
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Immich/data
  zfs set mountpoint=/mnt/immich main/Storage/Apps/Immich/data
  # Media — mount the Arr dataset, then shuffle the media/ subdir up (instant, same fs):
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Arr
  zfs set mountpoint=/mnt/media main/Storage/Apps/Arr
  mkdir -p /mnt/media && zfs mount main/Storage/Apps/Arr
  mv /mnt/media/media/* /mnt/media/ && rmdir /mnt/media/media
  mkdir /mnt/media/.truenas-app
  mv /mnt/media/{configs,logs,server,temp} /mnt/media/.truenas-app/ 2>/dev/null || true
  #   (nothing deleted — TrueNAS app data preserved for the future Borg backup)
  # References — same pattern:
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Calibre
  zfs set mountpoint=/mnt/references main/Storage/Apps/Calibre
  mkdir -p /mnt/references && zfs mount main/Storage/Apps/Calibre
  mv /mnt/references/ReferencesV2/* /mnt/references/ && rmdir /mnt/references/ReferencesV2
  mkdir /mnt/references/.truenas-app
  mv /mnt/references/{.stfolder,accumulated_most_frequent_nouns.csv,enf_export_bad_words.txt} \
     /mnt/references/.truenas-app/ 2>/dev/null || true
  #   (nothing deleted — preserved for the future Borg backup)
  # ownership (uids verified live: media 990, immich 979, gid 987):
  chown -R 990:987 /mnt/media /mnt/references
  chmod -R u+rwX,g+rwX,o-rwx /mnt/media /mnt/references
  chown -R 979:987 /mnt/immich
  chmod -R u+rwX,g+rwX,o-rwx /mnt/immich
  ```
  **Verify**: `df -h` shows the three mountpoints; spot-read each consumer's dirs as the
  service uid (transmission `70`, immich `979`, media `990`).
- [ ] **2.10** Lift the VM state (zvol confirmed in recon):
  ```bash
  cryptsetup luksOpen /dev/zvol/main/Storage/VMs/Melon-d6vpjk melon-old  # passphrase (I5)
  mount -o ro /dev/mapper/melon-old /mnt/melon-old
  rsync -aHAX --numeric-ids /mnt/melon-old/var/  /var/
  rsync -aHAX --numeric-ids /mnt/melon-old/home/ /home/
  rsync -aHAX --numeric-ids /mnt/melon-old/root/ /root/
  rsync -aHAX --numeric-ids --exclude=/media --exclude=/immich --exclude=/references \
        /mnt/melon-old/mnt/ /mnt/          # catches /mnt/archive-box and stragglers
  # exclude: /etc/ssh (keep the new host key), /nix, /boot, /dev, /proc, /sys, /run
  # /var/lib/swapfile is recreated by the config — skip it
  ```
  Copy the repo for future switches: `/tmp/repo → /home/daniel/repos/nixos` (carries
  `.git`, so the `git pull` + switch deploy flow works unchanged).
  **Verify**: `du -s` source vs target roughly matches; `/var/lib/forgejo` present;
  `sudo -u <service-uid> ls /mnt/…` reads data.
- [ ] **2.11** Enable auto-import + clean reboot: uncomment
  `boot.zfs.extraPools = [ "main" ]` in `~/repos/nixos`, then
  `nixos-rebuild switch --flake ~/repos/nixos#melon` and `reboot` (normal boot).
  **Verify**: `zpool list` shows the pool imported by `zfs-import-main.service`;
  datasets mounted; `systemctl --failed` empty.
  ⛔ **GATE 2**: user confirms the box is stable before decommissioning begins.
- [ ] **2.12** Service verification checklist (sign-off):
  - `systemctl --failed` empty; ssh/fail2ban/avahi/node+process exporters up
  - Prometheus: all melon targets up; Loki receives from onion's Alloy; Grafana renders
  - traefik: forgejo, searx, immich, arr UIs answer on internal names
  - transmission lists torrents from `/mnt/media/downloads`; navidrome scans
  - calibre-server + bookorbit read `/mnt/references`; forgejo clone/push works
  - `nixos-rebuild dry-build` OK; CI passes on melon again; unpoller still polls radish
    (UDM Pro Max) — unchanged
  ⛔ **GATE 2.12**: full checklist green + retention period elapsed (I8).

## Phase 3 — Decommission & handoff (after GATE 2.12)

Scope note (user decision, 2026-12-20): **no TrueNAS data is deleted in this project.**
Decommissioned software (tdarr, HAOS, copyparty, radish, the stopped NIXOS VM, all app
stores) simply stops running; its datasets stay untouched on `main` for a future
Borg-backup transition (out of scope).

Owner: `both`.

- [ ] **3.1** Record the dataset inventory for handoff: `zfs list -r main` saved to the
  migration scratch dir (the future Borg backup consumes this list).
- [ ] **3.2** Keep the VM zvol `main/Storage/VMs/Melon-d6vpjk` and the TrueNAS boot drive
  until the agreed retention period (I8) elapses — the rollback path stays alive.
- [ ] **3.3** After retention: remove the old melon host key from
  `secrets/secrets.nix` `systems`; `agenix -r`; switch. (Not before — the VM may still be
  rolled back to.)
- [ ] **3.4** Verify `zpool get failmode main` is `wait` (already set — no change needed).
- [ ] **3.5** Repurpose/remove the TrueNAS boot drive (user's call; closes the rollback
  window).
- [ ] **3.6** Docs: update `docs/debug.md` topology (drop the pumpkin row only — radish
  stays, it's the UDM Pro Max), mark
  `docs/persistence-plan.md` superseded, mark this plan done. Commit.
- [ ] **3.7** Retire uptime-kuma monitors targeting decommissioned pumpkin services
  (copyparty, smokeping/iPerf3, SMB checks) — the monitor list lives in uptime-kuma's
  state DB, not the flake, so it survives the lift and would alert forever otherwise.

## Rollback runbook (any point before 3.2)

1. Power off; select the TrueNAS drive in the BIOS boot menu.
2. TrueNAS boots; middleware re-imports the pool (it force-imports routinely).
3. If SMB shares fail (we changed mountpoints/shuffled dirs): from the TrueNAS shell:
   ```bash
   zfs inherit mountpoint main/Storage/Apps/Arr main/Storage/Apps/Calibre main/Storage/Apps/Immich/data
   zfs mount -a
   # reverse the in-dataset shuffles (all instant renames):
   mkdir -p /mnt/main/Storage/Apps/Arr/media
   mv /mnt/main/Storage/Apps/Arr/{books,clamav,downloads,movies,music,music_clean,old_music,tv} \
      /mnt/main/Storage/Apps/Arr/media/
   mv /mnt/main/Storage/Apps/Arr/.truenas-app/* /mnt/main/Storage/Apps/Arr/ 2>/dev/null
   rmdir /mnt/main/Storage/Apps/Arr/.truenas-app
   mkdir -p /mnt/main/Storage/Apps/Calibre/ReferencesV2
   find /mnt/main/Storage/Apps/Calibre -maxdepth 1 -mindepth 1 ! -name config -exec mv {} \
      /mnt/main/Storage/Apps/Calibre/ReferencesV2/ \;
   mv /mnt/main/Storage/Apps/Calibre/ReferencesV2/.truenas-app \
      /mnt/main/Storage/Apps/Calibre/ 2>/dev/null
   ```
   (`config/` is a separate dataset whose mountpoint never changed.) The chown pass is
   harmless to the VM: its CIFS mounts force `uid=media`.
4. Start the melon VM by hand (autostart was disabled at 2.1): UI or
   `midclt call vm.start <id>`. The VM boots its unchanged config and CIFS mounts.

## Verified facts (why the plan does what it does)

| Fact | Consequence |
|---|---|
| SCALE 25.10.7 = TrueNAS-fork OpenZFS **2.3.9**; pinned nixpkgs zfs **2.4.4** (superset) | import rw is safe; never `zpool upgrade` |
| SCALE clean shutdown does **not** export pools | `-f` import or matching `networking.hostId` |
| SMB datasets: `aclmode=restricted` → chmod/chown **EPERM** on ZFS ACLs | `aclmode=discard` before ownership pass; clone-test gate |
| zfs 2.4.4 supports kernels ≤ 7.2; default 6.18.66 is the tested pairing | don't use `linuxPackages_latest` |
| NixOS 26.05 boot import: only `fileSystems` (fsType=zfs) + `boot.zfs.extraPools` (upstream cache/scan units deleted) | stage `extraPools` until 2.11 |
| `boot.zfs.enabled` is a derived flag; module asserts `networking.hostId` | enable via `boot.supportedFilesystems = [ "zfs" ]` + set hostId |
| `nixos-install --flake` runs no activation; agenix decrypts at first boot before sshd-keygen | pre-seed the host key at `/mnt/etc/ssh/` |
| `nixos-facter` is not on the installer ISO; `git+file:` flake paths hide untracked files (plain paths don't) | `nix run` from pinned nixpkgs; use a plain-path flake and copy the repo **with** `.git` |
| VM disk is a zvol **or** a raw file (`vm.device.query` is ground truth) | 2.10 covers both |

## References

- [TrueNAS middleware @ release/25.10.10](https://github.com/truenas/middleware/tree/release/25.10.10)
- [TrueNAS API v25.10](https://api.truenas.com/v25.10/)
- [nixpkgs zfs.nix @ 3c1b4ae](https://raw.githubusercontent.com/NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277/nixos/modules/tasks/filesystems/zfs.nix)
- [zpool-import(8)](https://openzfs.github.io/openzfs-docs/man/master/8/zpool-import.8.html) ·
  [zfsprops(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zfsprops.7.html)
- [agenix module](https://github.com/ryantm/agenix/blob/main/modules/age.nix)
- [TrueNAS docs: Import Pool](https://github.com/truenas/documentation/blob/25.10/content/SCALETutorials/Storage/ImportPoolScale.md) ·
  [Permissions/ACL type](https://github.com/truenas/documentation/blob/25.10/content/SCALETutorials/Datasets/PermissionsSCALE.md)
