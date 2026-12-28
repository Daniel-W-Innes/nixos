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
| I10 | ✓ Boot unlock = **`boot.initrd.network.ssh`** (unlock from the workstation over SSH, user's choice 2026-12-20; config added in 1.5) | Phase 2.4 |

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
- `generic/autoUpgrade.nix` exists but is **not imported** (grep-verified 2026-12-20;
  no `nixos-upgrade` unit on the VM) — melon does **not** self-rebuild daily from the
  GitHub mirror, so the mirror is not load-bearing and there is no 18:00 revert
  hazard. Re-check if the file ever gets imported before cutover.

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
- [x] **0.6** Fill open inputs I1–I6; build the **share → dataset** map from
  `sharing.smb.query[].path` (strip `/mnt/`, longest-prefix match against `zfs list` names).
  Done: hardware + console access recorded (PowerEdge T430, iDRAC), share→dataset map
  in the recon findings above.

**Verify**: config.tar contains `freenas-v1.db`; inventory doc holds: pool name/guid/
layout, hostid, VM id + disk path + size + autostart value, dataset→share map with
original properties, schedules, UPS mode, system/apps dataset names.
⛔ **GATE 0**: inventory doc complete and reviewed — open inputs I5/I8 still pending
sign-off. **Rollback**: none (read-only).

## Phase 1 — Flake prep (melon still runs as VM)

### 1a — deploy to the VM (proves the zfs stack early)

Owner: `claude` (edits), `user` (deploy).

- [ ] **1.1** New `generic/server/zfs.nix` (imported where the other
  `generic/server/*.nix` are):
  - `boot.supportedFilesystems = [ "zfs" ]`, `networking.hostId = "5cdd15a7"` (matches
    SCALE → import needs no `-f`).
  - `boot.kernelPackages = lib.mkDefault pkgs.linuxPackages` — **required**:
    `min.nix:11` sets `linuxPackages_latest` (7.3.7) for all hosts, and zfs 2.4.4 is
    marked broken above 7.2 — the 1.2 build gate fails without this. (The VM's kernel
    downgrades at 1.3 — expected.)
  - `services.smartd` with explicit directives: `DEVICESCAN -a -o on -S on
    -s (S/../.././00) -s (L/../[1-7]/7/03)` — SHORT daily 00:00, LONG first Sunday
    03:00, matching the TrueNAS cron jobs (`smartd -q showtests` to confirm parsing).
  - scrub/snapshots live in **1.5**, not here — `autoScrub pools = [ "main" ]` would
    run `zpool scrub -w main` on the VM (no such pool → weekly failed unit), and
    `autoSnapshot` is inert until `com.sun:auto-snapshot=true` is set on the pool
    (review B4).
  (`services.zfs.trim` is on by default.)
- [ ] **1.2** Build gates: `nix flake check` (known pre-existing deadnix/statix failures
  excepted), `nix build .#checks.x86_64-linux.melon-vm-test`, CI build
  (`nixos-rebuild build --flake .#melon`).
- [ ] **1.3** User: switch the VM to this commit; verify all services healthy
  (Prometheus targets up, no failed units) — proves the 2.4.4 module builds and loads.
  Also confirm smartd stays green on virtio disks (it should skip non-ATA devices).
  Note: the kernel moves from 7.3.7 to the 6.18 line — expected. **Rollback**: revert
  commit + switch back.

### 1b — prepare, never deploy to the VM

Owner: `both`.

- [ ] **1.4** Generate the new host key (workstation):
  `ssh-keygen -t ed25519 -f melon-bare -N '' -C 'melon-bare-metal'`. Add the **public**
  key to `secrets/secrets.nix` `systems`, **keeping the old VM key**; rekey:
  `AGENIX_RULES=secrets/secrets.nix nix run github:ryantm/agenix#agenix -- -r`.
  **Verify**: `agenix -c` lists the new key; re-activate the VM — `/run/agenix/*` still
  provision (VM decrypts with its own key).
- [ ] **1.5** Cutover edits on a separate commit/branch (**never switched onto the VM**):
  - remove the **3 live** CIFS `fileSystems` entries (`arr.nix`, `immich.nix`,
    `bookorbit.nix`) + drop `pumpkin-smb-credentials` and `cifs` from
    `supportedFilesystems`. **Keep the `media` 990/987 user/group block in `smb.nix`**
    (daniel's `media` membership + ~15 services depend on it). `calibre.nix` is dead
    code (not imported — `server/all.nix`); delete the file or leave it, it changes
    nothing.
  - remove the copyparty exporter and retire its secret (`copyparty-metrics.age`), and
    retire `pumpkin-smb-credentials.age` (`secrets/secrets.nix:29-32,49-52`); smokeping:
    drop the `pumpkin.lc.brotherwolf.ca` host entry only (`visibility.nix:1140`);
    iperf: drop the pumpkin entry from the `iperf-probe.nix:26` loop (the stale
    `/run/iperf-probe/iperf3-pumpkin…prom` self-heals at the cutover reboot).
    unpoller **stays** — radish is the UDM Pro Max, unaffected.
  - `boot.zfs.extraPools = [ "main" ]` **commented out** (uncomment at 2.11).
  - `services.zfs.autoScrub = { enable = true; interval = "weekly"; pools = [ "main" ]; }`
    and `services.zfs.autoSnapshot = { enable = true; daily = 7; }` with the other
    four frequencies set explicitly (0 = off — the module otherwise creates all five
    timers with defaults). Inert until the pool exists and 2.8's
    `com.sun:auto-snapshot=true` (review B4).
  - **rescue boot entry** (2.7 depends on it — `min.nix:16` sets
    `systemd-boot.editor = false`, there is no `e`): add a
    `boot.loader.systemd-boot.extraEntries` entry with
    `systemd.unit=rescue.target` (exact form at edit time), or simply flip
    `editor = true` in the cutover commit. Both fine; pick at edit time.
  - **initrd ssh unlock** (I10): `boot.initrd.network.enable = true;`
    `boot.initrd.network.ssh = { enable = true; authorizedKeys = [ <daniel@onion key> ]; }`
    — from the very first boot the LUKS passphrase prompt appears on the
    workstation's ssh instead of the iDRAC console (NIC driver comes via the new
    facter.json's `availableKernelModules`).
  - transmission group-write fix (review H1): in `arr.nix` set
    `systemd.services.transmission.serviceConfig.UMask = "0002"` — upstream's 0066
    makes new downloads unreadable by the rest of gid 987.
  **Verify**: `nix flake check` + `nixos-rebuild build` (build only).
- [x] **1.6** User: physically install the new OS drive (leave it unassigned in TrueNAS). Verified 2026-12-27: detected as `sdf` (serial Z1X5Q6YB), unassigned, clean, 30°C.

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
- [ ] **2.3** Boot the NixOS installer via **iDRAC virtual media** (I4). **First check:
  `ls /sys/firmware/efi` succeeds** — if the T430 boots legacy BIOS, stop and re-plan
  2.4 (GRUB + BIOS boot partition instead of systemd-boot/ESP). Identify the new drive **by serial**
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
  Boot unlock (I10 = initrd-ssh): the passphrase set here gets typed into the
  workstation's ssh prompt at every boot (the initrd sshd, configured in 1.5) — the
  iDRAC console is only the Phase 2 shell, never the unlock surface.
- [ ] **2.5** Prepare the flake. Host labels: **[W]** = workstation, **[I]** = installer.
  **[W]** (the installer's sshd accepts root with no password, so push rather than
  pull): `rsync -a /home/daniel/repos/nixos/ root@10.8.8.140:/tmp/repo/` — keep
  `.git`: a plain-path flake includes untracked files (the hide-untracked trap is
  `git+file:` paths only), and the history lets melon's git-based deploy flow survive.
  **[W]** `scp melon-bare melon-bare.pub root@10.8.8.140:` — the keys exist only on
  the workstation.
  **[I]** Replace **two** files in `/tmp/repo/hosts/melon/` — facter.json alone can't
  fix `configuration.nix`'s import of the old `hardware-configuration.nix`, which
  pins the qemu-guest profile, the virtio initrd modules, and the old LUKS/ESP
  by-uuid devices:
  - `nixos-generate-config --root /mnt` (edit to the LUKS/ESP layout) → write over
    `hardware-configuration.nix`. **Strip any `swapDevices`** the generator picks up
    from the TrueNAS data disks' swap partitions — they would fight the 64 GiB
    swapfile (`configuration.nix:21-26`).
  - `nix run --option experimental-features 'nix-command flakes'
    github:NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277#nixos-facter -- -o
    facter.json` → copy into `/tmp/repo/hosts/melon/`.
  **[I]** Pre-seed the host key (**required**: agenix decrypts at first boot before
  sshd-keygen runs):
  ```bash
  mkdir -p /mnt/etc/ssh && chmod 755 /mnt/etc/ssh
  install -m 0600 /root/melon-bare     /mnt/etc/ssh/ssh_host_ed25519_key
  install -m 0644 /root/melon-bare.pub /mnt/etc/ssh/ssh_host_ed25519_key.pub
  ```
  **Verify**: facter.json shows real hardware; the new hardware-configuration.nix has
  no `qemu-guest` import and no swap devices; key perms correct. (The replaced
  hardware-configuration.nix rides in the working tree and gets committed at 3.6.)
  **Mid-cutover config fixes**: git.lc.brotherwolf.ca **is** melon, so it is offline
  from 2.2 until first boot — the normal edit→push→pull loop cannot run mid-cutover.
  If a config fix is needed while melon is down: rsync the workstation working tree
  over (2.5 pattern), or pull from the GitHub mirror
  `github.com/Daniel-W-Innes/nixos` (make sure it's pushed up to date **before**
  2.2). After cutover the normal flow resumes unchanged — same IP, forgejo data
  lifted with `/var/lib/forgejo`.
- [ ] **2.6** Install: `nixos-install --flake /tmp/repo#melon --no-root-passwd`.
  `/tmp` is the installer's tmpfs — it dies at reboot, so park the repo on the new
  root now: `mkdir -p /mnt/home/daniel && cp -a /tmp/repo /mnt/home/daniel/repos/nixos
  && chown -R daniel:users /mnt/home/daniel/repos` (2.10 reads it from here, not /tmp).
  **Verify**: completes; bootloader on the new ESP; repo present on `/mnt`. *Rollback: reboot → TrueNAS.*
- [ ] **2.7** First boot into **rescue** (stops services racing the mounts). There is
  no `e` (`editor = false` in min.nix) — use the rescue entry added in 1.5. This and
  2.8–2.10 are **iDRAC-console sessions as root**: rescue has no network and no sshd,
  and the fresh system has no authorized_keys yet (activation hasn't run). For the
  reservation check: `systemctl start NetworkManager`, then `ip addr` → `10.8.8.140`.
  **Verify**: boot OK; address is `10.8.8.140`.
  *Rollback: power off → boot TrueNAS → start VM by hand.*
- [ ] **2.8** Import the pool + baseline snapshots (all in rescue):
  ```bash
  zpool import                       # succeeds without -f if hostId matches SCALE's
  zpool import -f -N main          # -f fallback; -N = import without mounting
  zpool status                       # ONLINE, no errors
  zfs snapshot -r main@migration-pre
  zfs set com.sun:auto-snapshot=true main   # inheritable; NixOS autoSnapshot needs it
  zpool scrub main                 # integrity check — budget 8–24 h on ~36 TiB raidz1
  ```
  **Verify**: scrub completes clean (`zpool status` after); `com.sun:auto-snapshot`
  inherited `true` on `main`. The snapshot was taken first, so 2.9/2.10 may proceed
  while the scrub runs in the background — but GATE 2 requires it clean.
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
  ls -la /mnt/media/media                     # pre-check: a dotfile breaks the rmdir
  mv /mnt/media/media/* /mnt/media/ && rmdir /mnt/media/media
  mkdir /mnt/media/.truenas-app
  for d in configs logs server temp; do [ -d "/mnt/media/$d" ] && mv "/mnt/media/$d" /mnt/media/.truenas-app/; done
  #   (nothing deleted — TrueNAS app data preserved for the future Borg backup)
  # References — same pattern:
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Calibre
  zfs set mountpoint=/mnt/references main/Storage/Apps/Calibre
  mkdir -p /mnt/references && zfs mount main/Storage/Apps/Calibre
  ls -la /mnt/references/ReferencesV2         # pre-check for dotfiles
  mv /mnt/references/ReferencesV2/* /mnt/references/ && rmdir /mnt/references/ReferencesV2
  mkdir /mnt/references/.truenas-app
  for f in .stfolder accumulated_most_frequent_nouns.csv enf_export_bad_words.txt; do
    [ -e "/mnt/references/$f" ] && mv "/mnt/references/$f" /mnt/references/.truenas-app/; done
  #   (nothing deleted — preserved for the future Borg backup)
  # ⚠ .stfolder is syncthing folder identity — checked 2026-12-20: nothing outside
  #   the repo syncs ReferencesV2 (leftover marker), safe to move.
  # ownership (uids verified live: media 990, immich 979, gid 987). The VM's
  # /var/lib/nixos/uid-map comes over at 2.10 — that is what makes 979/990 exist
  # here, so the chown is safe. setgid makes *new* files/dirs inherit group 987
  # (H1: the CIFS uid-force is gone, real umasks apply; transmission's UMask fix is
  # in 1.5):
  chown -R 990:987 /mnt/media /mnt/references
  chmod -R u+rwX,g+rwX,o-rwx /mnt/media /mnt/references
  chown -R 979:987 /mnt/immich
  chmod -R u+rwX,g+rwX,o-rwx /mnt/immich
  find /mnt/media /mnt/references /mnt/immich -type d -exec chmod g+s {} +
  #   (immich's tmpfiles `e` rule resets /mnt/immich to 0700 on every switch —
  #   accepted: immich is its sole consumer)
  ```
  **Verify**: `df -h` shows the three mountpoints; spot-read each consumer's dirs:
  `setpriv --reuid=979 --regid=987 --clear-groups ls /mnt/immich`, and the same for
  990/987 on media/references and 70/987 on downloads (`sudo -u` takes a name, and
  the dynamic uids don't exist on this system yet).
- [ ] **2.10** Lift the VM state (zvol confirmed in recon). **The zvol is partitioned**
  — the LUKS header is on partition 2, not offset 0:
  ```bash
  cryptsetup luksOpen /dev/zvol/main/Storage/VMs/Melon-d6vpjk-part2 melon-old  # passphrase (I5)
  #   (or /dev/disk/by-uuid/1021daf9-b360-4497-a85d-c2b893abe079 — self-identifying)
  mount -o ro /dev/mapper/melon-old /mnt/melon-old
  rsync -aHAX --numeric-ids --exclude=/var/lib/swapfile /mnt/melon-old/var/  /var/
  rsync -aHAX --numeric-ids /mnt/melon-old/home/ /home/
  rsync -aHAX --numeric-ids /mnt/melon-old/root/ /root/
  rsync -aHAX --numeric-ids --exclude=/media --exclude=/immich --exclude=/references \
        /mnt/melon-old/mnt/ /mnt/          # catches /mnt/archive-box and stragglers
  ```
  The `/var` lift is the big one (Prometheus TSDB up to ~5 TB retention, Loki,
  influxdb) — hence the swapfile exclude (64 GiB, recreated by the config; the old
  comment said "skip it" but the command didn't). Only var/home/root/mnt are ever
  sources — /nix, /boot, /dev, /proc, /sys, /run are untouched by design, and
  `/var/lib/nixos/uid-map` **must** come over: it pins the dynamic uids 979/990 that
  2.9's chown used. Budget hours for /var; the whole cutover realistically spans
  1–2 days including the 2.8 scrub.
  Repo: already parked at `/home/daniel/repos/nixos` by 2.6 (carries `.git`, so the
  `git pull` + switch deploy flow works unchanged) — verify it's there.
  **Verify**: `du -s` source vs target roughly matches; `/var/lib/forgejo` present;
  `setpriv --reuid=990 --regid=987 --clear-groups ls /mnt/media` reads data.
- [ ] **2.11** Enable auto-import + clean reboot: uncomment
  `boot.zfs.extraPools = [ "main" ]` in `~/repos/nixos`, then
  `nixos-rebuild switch --flake ~/repos/nixos#melon` and `reboot` (normal boot).
  From here the workstation shell returns: `ssh melon` works (daniel's keys are now
  in place — activation ran at switch) — accept the new host fingerprint once.
  **Verify**: `zpool list` shows the pool imported by `zfs-import-main.service`;
  datasets mounted; `systemctl --failed` empty.
  ⛔ **GATE 2**: user confirms the box is stable before decommissioning begins.
- [ ] **2.12** Service verification checklist (sign-off):
  - `systemctl --failed` empty; ssh/fail2ban/avahi/node+process exporters up
  - Prometheus: all melon targets up; Loki receives from onion's Alloy; Grafana renders
  - traefik: forgejo, searx, immich, arr UIs answer on internal names
  - transmission lists torrents from `/mnt/media/downloads`; navidrome scans
  - bookorbit reads `/mnt/references` (calibre-server is **not** running — its module
    is dead code, `enable = false` in the closure); forgejo clone/push works
  - **write-path test** (H1 gate — read-only checks can't catch this): add a small
    torrent, confirm the new file is readable by gid 987 (`stat -c '%a %g'`) and
    navidrome/jellyfin sees it
  - node/process exporters up — note `firewallFilter -i enp8s0` (`prometheus.nix`) is
    onion's NIC and never matched melon (lo-only reachability, fine for melon's own
    prometheus); clean up to the real NIC name in Phase 3
  - zfs timers present: `systemctl list-timers | grep -i zfs` shows scrub plus only
    the snapshot frequencies enabled in 1.5
  - initrd ssh unlock proven: the 2.11 reboot was unlocked from the workstation ssh
    prompt (I10 test)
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
  stays, it's the UDM Pro Max) plus the pumpkin mentions in `CLAUDE.md:17`,
  `docs/debug.md:11`, `docs/debug/transmission.md:12-13`, `docs/debug/known-noise.md:16`,
  `docs/debug/planned-fixes.md:10`, `docs/debug/lidarr.md:9`,
  `docs/debug/worked-example.md:9`, and the stale comments `arr.nix:256,268`.
  (`docs/persistence-plan.md` does not exist on this branch — nothing to mark.) Mark
  this plan done; commit (including the replaced
  `hosts/melon/hardware-configuration.nix` + facter.json from 2.5).
- [ ] **3.7** Retire uptime-kuma monitors targeting decommissioned pumpkin services
  (copyparty, smokeping/iPerf3, SMB checks) — the monitor list lives in uptime-kuma's
  state DB, not the flake, so it survives the lift and would alert forever otherwise.
- [ ] **3.8** After the retention period (3.2) elapses: `zfs set canmount=off` the
  decommissioned TrueNAS datasets (`main/.system`, `main/ix-applications`,
  `main/ix-apps`, `main/.ix-virt`, stopped-VM/app datasets) — they stay on disk (no
  deletion) but stop mounting at every boot. The rollback runbook carries the reverse
  step.
- [ ] **3.9** Repo hygiene: dispose of the dead modules — `generic/server/calibre.nix`
  and `generic/autoUpgrade.nix` (the latter sets a daily self-rebuild from the GitHub
  mirror but is **not imported** — either wire it up deliberately or delete the file;
  an operator reading it assumes auto-updates run).

## Rollback runbook (any point before 3.2)

1. Power off; select the TrueNAS drive in the BIOS boot menu.
2. TrueNAS boots; middleware re-imports the pool (it force-imports routinely).
3. If SMB shares fail (we changed mountpoints/shuffled dirs): from the TrueNAS shell:
   ```bash
   zfs inherit mountpoint main/Storage/Apps/Arr main/Storage/Apps/Calibre main/Storage/Apps/Immich/data
   zfs unmount main/Storage/Apps/Arr main/Storage/Apps/Calibre main/Storage/Apps/Immich/data
   zfs mount -a    # inherit only changes the property — unmount first or mount -a skips them
   # if 3.8 already ran: zfs inherit canmount main/.system main/ix-applications main/ix-apps main/.ix-virt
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
| zfs 2.4.4 supports kernels ≤ 7.2; default 6.18.66 is the tested pairing; `min.nix:11` sets `linuxPackages_latest` (7.3.7) for **all** hosts | zfs.nix overrides `boot.kernelPackages` to the default line |
| `min.nix:16` sets `systemd-boot.editor = false` — no `e` at boot; rescue has no network/sshd; activation hasn't run at first boot | 1.5 adds a rescue entry; 2.7–2.10 are iDRAC-console sessions; ssh returns at 2.11 |
| The VM's virtio disk is GPT-partitioned (ESP + LUKS) | 2.10 opens `…-part2` (or the LUKS by-uuid), not the raw zvol |
| `services.zfs.autoSnapshot` snapshots nothing without `com.sun:auto-snapshot=true`; enabling it creates all five timers | `zfs set` at 2.8; explicit frequency counts in 1.5; timer check at 2.12 |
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
