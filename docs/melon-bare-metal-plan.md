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
| I2 | Machine hardware: model, RAM, free SATA/NVMe ports | Phase 0 |
| I3 | New OS drive: size/interface; TrueNAS boot drive type | Phase 1.7 |
| I4 | Console access for installer: IPMI or USB + monitor | Phase 2.3 |
| I5 | Melon VM root **LUKS passphrase** | Phase 2.10 |
| I6 | UPS attached to the box? which TrueNAS snapshot/scrub schedules to keep? | Phase 0 |
| I7 | Confirm unpoller leaves the flake when radish is decommissioned | Phase 1.6 |
| I8 | Rollback retention for the TrueNAS boot drive (suggest ≥ 2 weeks post sign-off) | Phase 3 |

## Global rules (never violate)

- **Never run `zpool upgrade`** on NixOS — kills the TrueNAS rollback path.
- **Never let the installer target a pool disk** — every disk is matched by serial
  against the Phase 0 topology record before any `parted`/`cryptsetup`/`mkfs`.
- **Never switch the melon VM to the cutover config** (CIFS entries removed) — only the
  Phase-1a commit is ever deployed to the VM.
- **Never destroy the VM zvol before Phase 3 sign-off** — it is what the TrueNAS
  rollback boots.

---

## Phase 0 — Recon & inventory (TrueNAS, read-only)

Owner: `both`. Run over SSH on TrueNAS; save **all** output to a scratch dir on the
workstation (outside the repo).

- [ ] **0.1** Record identity + pool topology
  ```bash
  hostid                                   # → reuse as NixOS networking.hostId
  zpool list -v && zpool status
  zfs list -r -o name,mountpoint,canmount,acltype,aclmode,aclinherit,xattr,casesensitivity <pool>
  zfs get -r mountpoint <pool>             # record inherited vs local (rollback needs this)
  zpool get all <pool> | grep -E 'feature@|failmode|autoexpand|multihost'
  ```
- [ ] **0.2** Config backup (downloadable job → returns `[job_id, url]`)
  ```bash
  midclt call core.download config.save '[{"secretseed": true}]' config.tar
  curl -fsS -o config.tar '<url>'
  ```
- [ ] **0.3** Enumerate shares, users, schedules, cron (SMART tests live in cron in 25.10), UPS
  ```bash
  midclt call sharing.smb.query
  midclt call user.query
  midclt call pool.snapshottask.query
  midclt call pool.scrub.query
  midclt call cronjob.query
  midclt call ups.config
  ```
- [ ] **0.4** Locate the melon VM's disk + autostart (zvol **or** raw file — do not assume)
  ```bash
  midclt call vm.query
  midclt call vm.device.query              # DISK device → attributes.path
  zfs list -t volume -r <pool>
  midclt call virt.instance.query          # legacy incus instances, if any
  midclt call virt.volume.query
  ```
- [ ] **0.5** Record system-dataset + apps locations (Phase 3 cleanup targets)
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

## Phase 1 — Flake prep (melon still runs as VM)

### 1a — deploy to the VM (proves the zfs stack early)

Owner: `claude` (edits), `user` (deploy).

- [ ] **1.1** New `generic/server/zfs.nix`:
  `boot.supportedFilesystems = [ "zfs" ]`, `networking.hostId = "<SCALE hostid from 0.1>"`
  (skips `-f` on import), `services.zfs.autoScrub.enable = true` (+ `pools`),
  snapshotting via `services.zfs.autoSnapshot` or `services.sanoid` per the recon'd
  schedules (`services.zfs.trim` is on by default). Import it where the other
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
  remove unpoller + copyparty exporter + pumpkin smokeping/iPerf3 probes, add
  `boot.zfs.extraPools = [ "<pool>" ]` **commented out** (uncomment at 2.11).
  **Verify**: `nix flake check` + `nixos-rebuild build` (build only).
- [ ] **1.6** User: physically install the new OS drive (leave it unassigned in TrueNAS).

## Phase 2 — Cutover (one-shot; master rollback = boot the TrueNAS drive)

Owner: `user` executes, `claude` assists. Preconditions: GATE 0 passed, Phase 1 done,
reservation-ready router, VM root LUKS passphrase at hand (I5).

- [ ] **2.1** Stop the VM + disable autostart: `midclt call vm.update <id> '{"autostart":
  false}'` (record the old value), stop it, confirm `status: STOPPED`. Re-run the 0.2
  config backup (final state). *Rollback: restart the VM — nothing else changed.*
- [ ] **2.2** Shut down TrueNAS (`poweroff`; do **not** export the pool — `-f`/hostid
  covers import). **Verify** the box is off. *Rollback: power back on — TrueNAS resumes.*
- [ ] **2.3** Boot the NixOS installer (USB/IPMI). Identify the new drive **by serial**
  (`ls -l /dev/disk/by-id`) and cross-check every other disk against the 0.1 topology.
  Note the NIC MAC (`ip link`) → user adds the router DHCP reservation (MAC →
  `10.8.8.140`). **Verify**: pool disks + new drive unambiguous; reservation live.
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
- [ ] **2.5** Prepare the flake (git-path flakes hide untracked files, so copy
  **without `.git`**): `rsync -a --exclude=.git <workstation>:/home/daniel/repos/nixos/
  /tmp/repo/`. Generate hardware data: `nixos-generate-config --root /mnt` (edit to the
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
- [ ] **2.6** Install: `nixos-install --flake /tmp/repo#melon --no-root-passwd`.
  **Verify**: completes; bootloader on the new ESP. *Rollback: reboot → TrueNAS.*
- [ ] **2.7** First boot into **rescue** (stops services racing the mounts): at the
  systemd-boot menu press `e`, append `systemd.unit=rescue.target` (needs console — I4).
  **Verify**: boot OK; `ip addr` shows `10.8.8.140` (reservation worked).
  *Rollback: power off → boot TrueNAS → start VM by hand.*
- [ ] **2.8** Import the pool + baseline snapshots (all in rescue):
  ```bash
  zpool import                       # succeeds without -f if hostId matches SCALE's
  zpool import -f -N <pool>          # -f fallback; -N = import without mounting
  zpool status                       # ONLINE, no errors
  zpool scrub <pool>                 # integrity check before any change
  zfs snapshot -r <pool>@migration-pre
  ```
  **Verify**: scrub completes clean (`zpool status` after).
- [ ] **2.9** ACL/ownership change — **test on a clone first**:
  ```bash
  zfs clone <pool>/Media@migration-pre <pool>/acl-test
  zfs set acltype=posix aclmode=discard aclinherit=discard <pool>/acl-test
  # chown/chmod a few files on the clone, read them back → then:
  zfs destroy <pool>/acl-test
  ```
  Then per dataset (`<pool>/Media` → `/mnt/media`, …):
  ```bash
  zfs snapshot <pool>/Media@pre-acl-change
  zfs set acltype=posix aclmode=discard aclinherit=discard <pool>/Media
  zfs set mountpoint=/mnt/media <pool>/Media
  mkdir -p /mnt/media && zfs mount <pool>/Media
  chown -R 990:987 /mnt/media          # media uid:gid; Immich → immich service uid
  chmod -R u+rwX,g+rwX,o-rwx /mnt/media
  ```
  (If `zfs mount` fails on pre-existing files at the mountpoint, remove them — the rescue
  boot prevents this race.) **Verify**: `df -h` shows the three datasets mounted;
  spot-read each consumer's directories as the service uid.
- [ ] **2.10** Lift the VM state (zvol or raw file per 0.4):
  ```bash
  cryptsetup luksOpen /dev/zvol/<pool>/<zvol> melon-old   # VM root passphrase (I5)
  # raw-file variant: losetup -Pf <file>, then cryptsetup on the partition
  mount -o ro /dev/mapper/melon-old /mnt/melon-old
  rsync -aHAX --numeric-ids /mnt/melon-old/var/  /var/
  rsync -aHAX --numeric-ids /mnt/melon-old/home/ /home/
  rsync -aHAX --numeric-ids /mnt/melon-old/root/ /root/
  # exclude: /etc/ssh (keep the new host key), /nix, /boot, /dev, /proc, /sys, /run
  ```
  Copy the repo for future switches: `/tmp/repo → /home/daniel/repos/nixos`.
  **Verify**: `du -s` source vs target roughly matches; `/var/lib/forgejo` present;
  `sudo -u <service-uid> ls /mnt/…` reads data.
- [ ] **2.11** Enable auto-import + clean reboot: uncomment
  `boot.zfs.extraPools = [ "<pool>" ]` in `~/repos/nixos`, then
  `nixos-rebuild switch --flake ~/repos/nixos#melon` and `reboot` (normal boot).
  **Verify**: `zpool list` shows the pool imported by `zfs-import-<pool>.service`;
  datasets mounted; `systemctl --failed` empty.
  ⛔ **GATE 2**: user confirms the box is stable before decommissioning begins.
- [ ] **2.12** Service verification checklist (sign-off):
  - `systemctl --failed` empty; ssh/fail2ban/avahi/node+process exporters up
  - Prometheus: all melon targets up; Loki receives from onion's Alloy; Grafana renders
  - traefik: forgejo, searx, immich, arr UIs answer on internal names
  - transmission lists torrents from `/mnt/media/downloads`; navidrome scans
  - calibre-server + bookorbit read `/mnt/references`; forgejo clone/push works
  - `nixos-rebuild dry-build` OK; CI passes on melon again; unpoller gone (I7)
  ⛔ **GATE 2.12**: full checklist green + retention period elapsed (I8).

## Phase 3 — Decommission & cleanup (after GATE 2.12)

Owner: `both`.

- [ ] **3.1** Copy `.system/configs-<uuid>/*.db` off the pool (last TrueNAS configs).
- [ ] **3.2** `zfs destroy <pool>/<zvol>` (VM disk — **only now** does the TrueNAS
  rollback stop working), then
  `zfs destroy -r <pool>/.system <pool>/ix-apps <pool>/.ix-virt`
  (+ `<pool>/ix-applications` if present).
- [ ] **3.3** Remove the old melon key from `secrets/secrets.nix` `systems`;
  `agenix -r`; switch.
- [ ] **3.4** `zpool set failmode=wait <pool>` (SCALE ships `failmode=continue`).
- [ ] **3.5** Remove/repurpose the TrueNAS boot drive (closes the rollback window).
- [ ] **3.6** Docs: update `docs/debug.md` topology (drop pumpkin/radish rows), mark
  `docs/persistence-plan.md` superseded, mark this plan done. Commit.

## Rollback runbook (any point before 3.2)

1. Power off; select the TrueNAS drive in the BIOS boot menu.
2. TrueNAS boots; middleware re-imports the pool (it force-imports routinely).
3. If SMB shares fail (we changed mountpoints): from the TrueNAS shell, per recon 0.1:
   `zfs inherit mountpoint <pool>/Media` (and the others) — restores `/mnt/<pool>/…` paths.
   The chown pass is harmless to the VM: its CIFS mounts force `uid=media`.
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
| `nixos-facter` is not on the installer ISO; flake paths ignore untracked files | `nix run` from pinned nixpkgs; repo copy without `.git` |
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
