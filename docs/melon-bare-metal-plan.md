# Melon bare-metal migration — actionable plan

Status: **In progress** — cutover executed 2026-12-28/29, service recovery completed
2026-12-30 (see "Cutover execution log"); 2.1–2.12 done (pia-port-forward excepted —
pre-existing, issue 20). ⛔ **GATE 2.12 sign-off pending** — it starts the I8
retention clock (I8 decided 2026-12-30: minimum 2 weeks from sign-off; a serious
post-migration incident resets the clock). Research complete 2026-12-20;
adversarial reviews #1, #2 and the GPT review applied. Checkboxes track progress.
Supersedes `docs/persistence-plan.md` (local ZFS datasets replace NFS-to-pumpkin).

**Owners**: items are tagged `user` (physical access, router, passphrases, commits),
`claude` (flake edits, docs), or `both`. Claude leaves diffs uncommitted — user commits.

**Gates**: steps marked ⛔ **GATE** require an explicit sign-off before continuing.

## Review disposition (final plan)

This revision applies adversarial review #2 (`docs/reports/2026-12-20-melon-bare-metal-plan-adversarial-review-2.md`)
in full, and adopts from the GPT review (`…-review-gpt.md`) the items review #2's
cross-check judged defensible. Main changes from the previous revision:

- **1.1** kernel override is `lib.mkForce` (B1); smartd directives rewritten as one
  alternation in `defaults.autodetected` + `-q nodev0` for the VM phase (B8).
- **1.5** initrd-ssh gains `hostKeys = [ /etc/melon-bare ]` — **amended from review
  #2's `/root/melon-bare`**: the key must be readable by every machine that builds
  this commit, and the melon CI runner is the **non-root** `gitea-runner` user while
  `/root` is 0700 (verified live 2026-12-28) — a `/root` path breaks post-cutover CI.
  `/etc/melon-bare` (0644) adds no exposure the initrd's world-readable store copy
  doesn't already have.
- **2.3** `passwd root` on the installer (B6); record the serial cross-check to
  scratch; restart the installer network after the DHCP reservation (M5).
- **2.4** second independent disk confirmation immediately before `parted` (GPT H2).
- **2.6** `--root-passwd`, not `--no-root-passwd` (B5 — locked root kills rescue's
  sulogin); `nixos-enter` for the repo chown (M3).
- **2.7** explicit **one-time** boot override to the new drive (M4) — the persistent
  order keeps pointing at the TrueNAS drive, which is what makes rollback a plain
  reboot. Unlock happens over initrd ssh from the workstation.
- **2.8** `zpool import -N main` (a bare `zpool import` only *lists* — B7); pool-GUID
  cross-check (GPT H4); boot-pool warning; scrub/mutation concurrency made an explicit
  accepted risk (GPT H7).
- **2.9** clone test on all three datasets with dedicated mountpoints (M1/C4); the
  explicit `zfs mount` calls are gone — `zfs set mountpoint` auto-mounts (M1);
  per-dataset manifests + transactions (GPT C2/M9); rollback contract for SMB access
  stated up front (GPT C1).
- **2.10** corrected rsync excludes (`/lib/swapfile`, `/daniel/repos` — B3/B4);
  measured payload (74G `/var`, 2026-12-28) replaces the "up to 5 TB" guess (H10);
  dry-run completeness re-check (H9); git-state verify (B3).
- **Rollback runbook** — `zfs inherit` self-remounts (M1); per-dataset unmount
  fallback (C5); Calibre `find` fixed; VM autostart restored (GPT M8); SMB re-access
  step + snapshot-rollback option (GPT C1); 2.9 manifests consumed (GPT C2).
- **Phase 1.7** (new) — pre-cutover checks: boot-mode recon (✓ already verified
  live, see below), long SMART on the new drive (H6), VM usage measurement (H10),
  offline repo+key copy (GPT M7), I5/I8 sign-off.
- **Phase 3** — uptime-kuma monitor retirement moves to right after GATE 2.12 (they
  alert for the whole retention window otherwise); TrueNAS `auto-*` snapshot cleanup
  (M2); canmount target list taken from the 3.2 inventory (GPT M10); interim-recovery
  note (GPT M6); NIC-name cleanup re-added to repo hygiene.
- **Accepted risks made explicit** (new section): no independent backup of the three
  modified datasets (GPT H5); scrub runs concurrently with 2.9/2.10 (GPT H7); initrd
  host-key exposure (B2/C3/H1).

The GPT review's "NO-GO" verdict is not adopted wholesale: review #2 verified from
source several mechanisms the GPT review challenged (install-time activation, hostid
import, agenix boot-time materialization), and the manifest/scrub/backup items above
close its concrete gaps.

## Open inputs — fill these before starting (owner: user)

| # | Input | Needed at |
|---|---|---|
| I1 | Pool layout: drive count, vdev/raidz level, pool name | Phase 0 |
| I2 | ✓ Dell PowerEdge T430 (SN 1X3PT52); 5/8 3.5" bays used → 3 free for the new drive | Phase 0 |
| I3 | ✓ **ST2000NM0033** (Constellation ES.3, 2TB, 7200rpm, SATA 6Gb/s, CMR, enterprise) chosen over ST2000DL003 / WD1002FAEX — all three are SATA; SMART ✓ PASSED on onion (0 reallocated/pending/uncorrectable, 0 CRC, 19,458 POH, no ATA lock, 512n); long self-test → **1.7** (smartctl on TrueNAS needs root); TrueNAS boot mode + boot-drive layout → **1.7** | Phase 1.7 |
| I4 | ✓ iDRAC (IPMI 2.0, KCS) — remote console + virtual media for the installer | Phase 2.3 |
| I5 | Melon VM root **LUKS passphrase** | Phase 2.10 |
| I6 | ✓ UPS attached to the box? which TrueNAS snapshot/scrub schedules to keep? | Phase 0 |
| I7 | ✓ radish = UDM Pro Max hardware (not on pumpkin) — unaffected; **unpoller stays in the flake** | Phase 1.6 |
| I8 | ✓ **Decided 2026-12-30**: rollback retention for the TrueNAS boot drive + VM zvol = **minimum 2 weeks from the GATE 2.12 sign-off** (clock not started — sign-off still pending); a serious post-migration incident **resets the clock**; the user re-confirms before any 3.4/3.6/3.8 step runs | GATE 2 |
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
- `failmode=wait` already set (plan step 3.5 becomes verify-only). All `feature@` flags
  within zfs 2.4.4 (raidz_expansion, block_cloning, zstd, … enabled).
- Melon VM root-fs stragglers: `/mnt/archive-box` (4K, uid-911 leftover) — covered by an
  extra rsync of `/mnt` minus the three mountpoints.
- `generic/autoUpgrade.nix` exists but is **not imported** (grep-verified 2026-12-20;
  no `nixos-upgrade` unit on the VM) — melon does **not** self-rebuild daily from the
  GitHub mirror, so the mirror is not load-bearing and there is no 18:00 revert
  hazard. Re-check if the file ever gets imported before cutover.

## Live-verified since the reviews (2026-12-28, SSH to melon + pumpkin)

- **TrueNAS boots UEFI**: `/sys/firmware/efi` present. Boot drive `sdc` (WD1003FZEX)
  carries a bios_grub partition + ESP + ZFS partition → UEFI-bootable; the rollback
  path is UEFI, and 2.4's ESP plan is correct. Data disks (sda/sdb/sdd/sde) have a
  single ZFS partition each — **no swap partitions** (SCALE 25.10), confirming the
  2.5 swapDevices stance. Hostid reconfirmed `5cdd15a7`.
- **No child datasets** under the 2.9 shuffle dirs: `main/Storage/Apps/Arr` has no
  children; Calibre's only child is `config` (already excluded by the rollback
  runbook) — the `mv` EBUSY risk is closed.
- **New drive state**: `sdf` (serial Z1X5Q6YB) currently carries a single leftover
  Linux-filesystem partition (1.8T). Expected — 2.4's `mklabel gpt` destroys it; the
  serial match remains the guard. smartctl exists on TrueNAS but needs root, so the
  long self-test stays a 1.7 user step.
- **VM payload measured** (the 2.10 free-space gate): root fs 346G/491G used (75%);
  `/var` **74G**, `/home` 1.8G, `/root` 4K; swapfile 64G; `/var/lib/nixos/uid-map`
  present. The lift is ~76G onto a ~1.8T partition — headroom is not a constraint
  (the 5TB Prometheus retention cap never materializes on a 500G zvol).
- **VM repo clone** is on branch `tandoor` (HEAD 560d709, clean) — not the Phase-1a
  commit. The 2.10 `--exclude=/daniel/repos` is load-bearing: without it the parked
  cutover repo would be replaced by a *tandoor* checkout.
- **CI runners run as non-root** (`User=gitea-runner` on melon, same pattern on
  onion) — the reason the initrd hostKeys path must be build-readable by non-root
  (see 1.4/1.5: `/etc/melon-bare`, not `/root/…`).
- **TrueNAS scrub duration is ~3.3 days, not 8–24 h** (live `zpool status`,
  2026-12-28): the weekly Sunday-00:00 scrub of `main` runs ~180 M/s over 52 T —
  started Dec 27 00:00, 42% done at ~36 h, ~2 days remaining. The pool therefore
  scrubs roughly half of every week. While it runs, the VM zvol's scattered-read
  latency starved transmission's startup past its 600 s start timeout (the 1.3
  switch failure, recovered 2026-12-28: `zpool scrub -s main` freed the D-state
  daemon, but it became an unreapable zombie still defeating the config-dir
  lock — cleared via `nixos-rebuild boot` (writes the boot entry without
  activation) + reboot; transmission started cleanly once the namespace came
  up).
  Re-read 2.8 with this duration: the post-import scrub on NixOS will also take
  ~3 days, so the 2.9/2.10 concurrency acceptance and the GATE 2 timeline should
  assume scrub-throttled I/O throughout — or stop the scrub (`zpool scrub -s`) if
  sequencing matters more than scrub progress (progress is lost; it reruns next
  Sunday).
- **Melon `/boot` is root-only** (`fmask=0077,dmask=0077`) — and the key rides only
  in the ESP initrd (appended by initrdSecrets at bootloader-install time), never in
  the store copy, so the exposure surface is the root-only ESP file alone (corrected
  2026-12-28; see Accepted risks).

## Cutover execution log (2026-12-28/29)

- **2.3** — the iDRAC virtual CD crashed the UEFI pre-boot environment (BIOS
  2.12.1, "invalid opcode"); the installer booted from a **USB stick** instead.
  Device letters shifted on the installer (new drive = `sdg`, TrueNAS boot =
  `sdf`) — every destructive command used the serial-guarded by-id path.
  Reservation `44:a8:42:3e:f3:94` → `.140`; the old `.104` lease coexists as a
  secondary address until a fresh DHCP request (first boot did that).
- **2.6** — the 64G swapfile's first-boot creation is a full `dd` (~5–10 min,
  pinned swap.nix uses dd for ext4); the parked-repo `cp -a` nested under the
  pre-created `~/repos/nixos` dir and was hoisted.
- **2.7** — root-over-ssh is blocked by design (`generic/ssh.nix:21`
  `PermitRootLogin no`), and iDRAC-console pastes corrupt key material (a
  pasted authorized_key came out mangled; the fix was `grep`-ing the key out of
  the parked repo on the machine itself). Rescue access used
  `systemd.debug-shell=1` (passwordless root on tty9, `Alt+F9`), then
  `passwd daniel` + a hand-written `/etc/sudoers` granting daniel NOPASSWD
  (activation regenerates sudoers at the 2.11 switch). All 2.8–2.10 work runs
  from the workstation as `ssh daniel@ … sudo`. Firewall is not loaded in
  rescue; sshd needed a manual start.
- **2.8** — scrub was started then **stopped** (`zpool scrub -s`, 21:15) per
  the plan's own option: it and 2.9's ownership pass were throttling each other
  (scrub 2.7% done, 1d7h ETA). It re-runs via the autoScrub timer next Sunday
  and must come back **clean before Phase 3** decommissioning.
- **2.9** — `ReferencesV2` contained two dotfile dirs (`.calnotes`,
  `.caltrash`) the mv glob skipped — moved explicitly and appended to the
  manifest. Remote shell is zsh: globs and `[ -d ]` tests against the 770
  root-owned trees must run inside `sudo sh -c` (zsh reports EACCES as "no
  matches found"). Manifests live in `/root/migration-scratch/`.
  `/mnt/immich`'s owner displays as `systemd-oom` (fresh-install uid 979)
  until 2.10's uid-map re-pins it at the 2.11 activation — expected.
- **2.10** — the first `/var` rsync failed on `/var/empty` (exit 23): NixOS
  activation makes it immutable (`+i` — `activation-script.nix`), and immutable
  inodes reject time-setting even for root. Fixed via `chattr -i` + incremental
  re-run + `chattr +i` (the follow-up dry-run no longer lists it). All four
  rsyncs + verify green — dry-runs show only live-system drift (2.11 followed
  immediately): no diffs under forgejo/prometheus/loki/influxdb/traefik/
  uptime-kuma; uid-map present; 990:987 reads /mnt/media; B3 git gate passed.
- **2.11** — per plan. Post-boot `systemctl --failed` is not empty:
  init-bookorbit-network, lidarr-search-drip, pia-port-forward, podman-mixarr,
  prometheus — carried into 2.12. The multi-path `findmnt -t zfs /mnt/media
  /mnt/references /mnt/immich` verify form returns nothing (findmnt takes one
  path per call); single-path checks all green.
- **2.12 recovery (2026-12-29/30)** — the failed units traced to a systemic
  corruption class: first-boot initdbs had run in the rsync *target* dirs before
  the lift, so the state rsync produced **mixed clusters** (VM data files +
  fresh catalog/pg_control files). Fix per service: forgejo + bookorbit recovered
  by swapping the container's whole pgdata dir for the snapshot's clean-shutdown
  copy (`cp -a /mnt/melon-old/var/lib/<svc>/postgres…` — the VM had stopped both
  postgres clusters cleanly; the snapshots' `pg_controldata` confirmed
  `shut down` + real NextXIDs). Audiomuse rebuilt instead (fresh DB + relfilenode
  surgery for the recovered heap files + CSV re-import of every live table; the
  snapshot's WAL was truncated for that cluster). Supporting fixes: stale
  netavark DNAT shadow rules (old-generation IPs first in the chain) deleted by
  nft handle; the pre-nuke aardvark-dns respawned and its bookorbit-net
  nameserver line corrected; missing pg_subtrans segments zero-filled; snapshot-era
  xmax markers (UPDATE/REINDEX hang forever) bypassed via COPY round-trip; arr
  API keys restored from the migrated config.xml (the rsync'd keys were valid all
  along — no agenix rekey needed); podman storage, the uid-shift ownership storm,
  loki/prometheus WALs, mixarr, and the stale bridge/DNAT damage recovered in the
  same pass. Full write-up: `docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md`.
  Outstanding: pia-port-forward (issue 20), transmission boot-ordering + uid pins
  (issue 19 follow-ups), and the Phase-3 items.
- **Immich outage (2026-12-29 15:59 EST → 2026-12-30 15:22 EST)** — a fourth
  member of the issue-19 class: immich-server crash-looped (~9 s cycle) on its
  startup migration introspection (`PostgresError 42703: column "schema_name" of
  relation "vchordrq_sampled_queries" does not exist`), traced to **TOAST
  corruption in `pg_rewrite`** (`pg_toast_2618`, `unexpected chunk size 618
  (expected 1996)` — even `DROP VIEW` dies reading the torn rule). The native
  postgres cluster (`/var/lib/postgresql/17`: DBs immich 1.3 G + dawarich 26 M)
  had never been checked by the recovery pass. Fixed by swapping the cluster for
  the VM's clean-shutdown copy from `/mnt/melon-old` (the forgejo/bookorbit
  pattern, `pg_controldata` verified `shut down` first); the corrupt cluster is
  preserved as `/var/lib/postgresql/17.mixed-20261230`. Cost: immich + dawarich
  DB state reset to VM shutdown (Dec 28 15:22 EST — the copied cluster's mtime).
  Verified: :2283 ping 200,
  NRestarts=0, telemetry 8081/8082 up, uptime-kuma monitor #7 green. (Note: the
  live immich uid is **995**, not the 979 the 2.9 chown used — the uid-shift
  storm; pinning is the open issue-19/21 follow-up. Full write-up:
  `docs/reports/2026-12-30-immich-pg-rewrite-toast-corruption.md`.)
- **Loki ingestion outage (2026-12-29 14:03 EST → 2026-12-30 15:05 EST)** — the
  recovery pass had renamed loki's WAL dirs to `wal.broken-*` without recreating
  `wal/`, so loki 500'd every push (`create new segment file: open wal/00000001:
  no such file or directory`) and alloy dropped all journal batches. Recreated
  `wal/` + chowned + restarted loki; ingestion verified 2026-12-30 15:20 EST.
  `wal.broken-*` dirs are deletable leftovers.

## Global rules (never violate)

- **Never run `zpool upgrade`** on NixOS — kills the TrueNAS rollback path.
- **Never let the installer target a pool disk** — every disk is matched by serial
  against the Phase 0 topology record before any `parted`/`cryptsetup`/`mkfs`, with a
  second independent confirmation immediately before the destructive step.
- **Never switch the melon VM to the cutover config** (CIFS entries removed) — only the
  Phase-1a commit is ever deployed to the VM.
- **Never delete TrueNAS data in this project** — decommissioning stops software, it does
  not remove data (the future Borg-backup transition is out of scope). In particular the
  VM zvol stays: it is what the TrueNAS rollback boots.

## Accepted risks (explicit)

- **No independent backup of the three modified datasets** (Arr, Calibre,
  Immich/data): the safety net is on-pool snapshots (`migration-pre`, three
  `pre-acl-change`) plus the untouched VM zvol. Pool failure during migration is
  outside the rollback guarantee (GPT H5 — accepted).
- **The 2.8 scrub runs concurrently with 2.9/2.10** rather than gating them: the
  serial ordering costs another 8–24 h, the pre-modification snapshot is the logical
  safety net, and every 2.9/2.10 step is reversible. GATE 2 still requires the scrub
  clean before any decommissioning (GPT H7 — accepted with mitigation).
- **Initrd host-key exposure**: `hostKeys = [ /etc/melon-bare ]` appends the host
  private key to the initrd on the ESP at bootloader-install time (systemd-boot
  supports initrd secrets; the store-path initrd never contains the key — verified
  2026-12-28). The `/boot` copy is root-only (fmask=0077), so exposure is the ESP
  file only. Accepted for a home setup: no binary-cache pushes, and anyone who can
  read the ESP can also reach the box physically or via a local account. The
  alternative (a separate initrd key or `ignoreEmptyHostKeys`) buys a fingerprint
  mismatch at every unlock instead.
- **Post-retention the OS drive is a single point of failure** until the future
  Borg-backup transition lands (out of scope). Interim recovery = rebuild from the
  flake + agenix via the 2.4–2.6 pattern; persistent root state is unprotected in
  the meantime.

---

## Phase 0 — Recon & inventory (TrueNAS, read-only)

Owner: `both`. Run over SSH on TrueNAS; save **all** output to a scratch dir on the
workstation (outside the repo).

- [x] **0.1** Record identity + pool topology
  ```bash
  hostid                                   # → reuse as NixOS networking.hostId
  zpool list -v && zpool status
  zpool get guid main                      # → pool GUID, cross-checked at 2.8
  zfs list -r -o name,mountpoint,canmount,acltype,aclmode,aclinherit,xattr,casesensitivity main
  zfs get -r mountpoint main             # record inherited vs local (rollback needs this)
  zpool get all main | grep -E 'feature@|failmode|autoexpand|multihost'
  ```
- [x] **0.2** Config backup (downloadable job → returns `[job_id, url]`; the URL is
  *relative* (`/_download/<id>?auth_token=…`) with a 300 s token — prefix the NAS
  host and download promptly)
  ```bash
  midclt call core.download config.save '[{"secretseed": true}]' config.tar
  curl -fsS -o config.tar "https://<truenas-host><url>"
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
original properties, schedules, UPS mode, system/apps dataset names; the 0.1
`zfs list -r` shows **no child datasets** inside the 2.9 shuffle dirs (live-verified
2026-12-28: Arr has none, Calibre has only `config`).
⛔ **GATE 0**: inventory doc complete and reviewed. Open inputs I5/I8 still pending
sign-off (I8 before GATE 2, I5 before 2.10). **Rollback**: none (read-only).

## Phase 1 — Flake prep (melon still runs as VM)

### 1a — deploy to the VM (proves the zfs stack early)

Owner: `claude` (edits), `user` (deploy).

- [x] **1.1** New `generic/server/zfs.nix` (imported where the other
  `generic/server/*.nix` are):
  - `boot.supportedFilesystems = [ "zfs" ]`, `networking.hostId = "5cdd15a7"` (matches
    SCALE → import needs no `-f`).
  - `boot.kernelPackages = lib.mkForce pkgs.linuxPackages` — **required**:
    `min.nix:11` sets `linuxPackages_latest` (7.3.7) for all hosts via a plain
    (non-`mkDefault`) `mkMerge` definition, so `mkDefault` loses regardless of import
    order — `mkForce` is the only thing that wins. zfs 2.4.4 is marked broken above
    7.2 (`kernelMaxSupportedMajorMinor`), so the 1.2 build gate fails without this.
    No other kernelPackages override exists in the repo. (The VM's kernel moves from
    the 7.3 line to the default 6.18 line at 1.3 — expected.)
  - `services.smartd` with explicit directives — they belong in
    `defaults.autodetected` (the module writes `DEVICESCAN <defaults.autodetected>`),
    **not** in `extraOptions` (CLI flags):
    ```nix
    services.smartd = {
      enable = true;
      defaults.autodetected = "-a -o on -S on -s (S/../.././00|L/../0[1-7]/7/03)";
      extraOptions = [ "-q" "nodev0" ];   # VM phase only — REMOVE in the 1.5 cutover commit
    };
    ```
    SHORT daily 00:00 + LONG first Sunday 03:00 as **one alternation** — two `-s`
    directives would silently drop the first, and day-of-month is formatted `%02d` so
    `[1-7]` never matches (it must be `0[1-7]`). `-q nodev0`: smartd scans only
    `/dev/sd*|hd*|nvme*|megaraid`, finds nothing on virtio and would exit 17 —
    failing the `Type=notify` unit; nodev0 exits 0. On bare metal (1.5) the real
    disks are scanned. Confirm parsing with `smartd -q showtests`.
  - scrub/snapshots live in **1.5**, not here — `autoScrub pools = [ "main" ]` would
    run `zpool scrub -w main` on the VM (no such pool → weekly failed unit), and
    `autoSnapshot` is inert until `com.sun:auto-snapshot=true` is set on the pool
    (review B4).
  (`services.zfs.trim` is on by default.)
- [x] **1.2** Build gates: `nix flake check` (known pre-existing deadnix/statix failures
  excepted), `nix build .#checks.x86_64-linux.melon-vm-test`, CI build
  (`nixos-rebuild build --flake .#melon`).
- [x] **1.3** User: switch the VM to this commit; verify all services healthy
  (Prometheus targets up, no failed units) — proves the 2.4.4 module builds and loads.
  Also confirm smartd stays green on virtio disks (with `-q nodev0` it finds no
  devices and exits 0 — no failed unit).
  Note: the kernel moves from the 7.3 line to the 6.18 line — expected. **Rollback**: revert
  commit + switch back.

### 1b — prepare, never deploy to the VM

Owner: `both`.

- [x] **1.4** Generate the new host key (workstation):
  `ssh-keygen -t ed25519 -f melon-bare -N '' -C 'melon-bare-metal'`. Install a copy
  for the build machines: `install -m 0644 melon-bare /etc/melon-bare` — **not
  `/root/…`**: melon's CI runner builds as non-root `gitea-runner` and `/root` is
  0700, so a `/root` path breaks post-cutover CI; 0644 adds no exposure the initrd's
  store copy doesn't already have (1.5). Add the **public**
  key to `secrets/secrets.nix` `systems`, **keeping the old VM key**; rekey:
  `AGENIX_RULES=secrets/secrets.nix nix run github:ryantm/agenix#agenix -- -r`.
  **Verify**: `agenix -c` lists the new key; re-activate the VM — `/run/agenix/*` still
  provision (VM decrypts with its own key).
- [x] **1.5** Cutover edits on a separate commit/branch (**never switched onto the VM**):
  - remove the **3 live** CIFS `fileSystems` entries (`arr.nix`, `immich.nix`,
    `bookorbit.nix`) + drop `pumpkin-smb-credentials` and `cifs` from
    `supportedFilesystems`. **Keep the `media` 990/987 user/group block in `smb.nix`**
    (daniel's `media` membership + ~15 services depend on it). `calibre.nix` is dead
    code (not imported — `server/all.nix`); deleted — it referenced the retired
    `pumpkin-smb-credentials` secret.
  - remove the copyparty exporter and retire its secret (`copyparty-metrics.age`), and
    retire `pumpkin-smb-credentials.age` (`secrets/secrets.nix:29-32,49-52`); smokeping:
    drop the `pumpkin.lc.brotherwolf.ca` host entry only (`visibility.nix:1140`);
    iperf: drop the pumpkin entry from the `iperf-probe.nix:26` loop (the stale
    `/run/iperf-probe/iperf3-pumpkin…prom` self-heals at the cutover reboot).
    unpoller **stays** — radish is the UDM Pro Max, unaffected.
  - `boot.zfs.extraPools = [ "main" ]` **commented out** (uncomment at 2.11).
  - `services.zfs.autoScrub = { enable = true; interval = "weekly"; pools = [ "main" ]; }`
    and `services.zfs.autoSnapshot = { enable = true; daily = 7; }` with the other
    four frequencies set explicitly to 0 — the module creates **all five timers**
    regardless (0 only skips snapshot *creation*; cleanup still runs, prefix-scoped).
    Inert until the pool exists and 2.8's `com.sun:auto-snapshot=true` (review B4/M6).
  - **rescue access** (2.7 depends on it — `min.nix:16` sets
    `systemd-boot.editor = false`, there is no `e`): flip
    `boot.loader.systemd-boot.editor = lib.mkForce true` in
    `hosts/melon/configuration.nix` (chosen over `extraEntries`: the builder
    copies kernels under hashed store-subdir names, unknowable at edit time, so
    a static entry would be stale from day one). At 2.7: `e` at the boot menu,
    append `systemd.unit=rescue.target`, boot. Restore `editor = false` at 3.9.
  - **initrd ssh unlock** (I10): `boot.initrd.network.enable = true;` and
    ```nix
    boot.initrd.network.ssh = {
      enable = true;
      authorizedKeys = [ <daniel@onion key> ];
      hostKeys = [ /etc/melon-bare ];   # REQUIRED — the module asserts non-empty
    };
    ```
    From the very first boot the LUKS passphrase prompt appears on the workstation's
    ssh instead of the iDRAC console (NIC driver comes via the new facter.json's
    `availableKernelModules`). The initrd fingerprint is **stable** — it is the same
    key the system sshd uses (pre-seeded at 2.5), so the workstation's known_hosts
    settles once. The key is copied by the initrdSecrets script at
    **bootloader-install time**, not build time (the script embeds the literal
    path; verified 2026-12-28: the vm-test's disk-image VM died with
    `cp: cannot stat '/etc/melon-bare'`). So **every machine that installs this
    config's bootloader needs `/etc/melon-bare`**: the installer (2.6) and melon
    itself for every post-cutover switch (2.5's `/mnt/etc` install). Build-only
    machines (onion's toplevel builds, CI's `nixos-rebuild build`) never read the
    file — the 1.4 onion copy is belt-and-braces. The vm-test harness disables
    initrd-ssh (`tests/vm-test-module.nix`) — its guest installs the bootloader
    without the file and never unlocks LUKS. Exposure trade-off: see Accepted
    risks.
  - transmission group-write fix (review H1): in `arr.nix` set
    `systemd.services.transmission.serviceConfig.UMask = lib.mkForce "0002"` —
    upstream's 0066 (a plain definition in the nixpkgs module, so mkForce is
    required — plain 0002 conflicts at eval) makes new downloads unreadable by
    the rest of gid 987.
  **Verify**: `nix flake check` + `nixos-rebuild build` (build only).
- [x] **1.6** User: physically install the new OS drive (leave it unassigned in TrueNAS). Verified 2026-12-27: detected as `sdf` (serial Z1X5Q6YB), unassigned, clean, 30°C. **2026-12-28 addendum**: `sdf` currently carries a single leftover Linux-filesystem partition (1.8T) — expected, 2.4's `mklabel gpt` destroys it; the serial match is the guard.
- [x] **1.7** Pre-cutover checks & inputs (owner: `user`; all before Phase 2):
  Completed pre-cutover 2026-12-28 (all sub-items below ✓-verified in-line).
  - **Boot mode** — ✓ already verified live (2026-12-28): TrueNAS boots **UEFI**
    (`/sys/firmware/efi` present) and the boot drive `sdc` has both a bios_grub
    partition and an ESP, so the rollback path is UEFI. Remaining user record: the
    current firmware boot order (iDRAC BIOS screen) — it stays **untouched** for the
    whole migration; 2.7 uses a one-time override, which is what keeps rollback a
    plain reboot.
  - **Long SMART on the new drive** (GPT H6): `sudo smartctl -t long /dev/sdf`
    (re-verify the serial Z1X5Q6YB first), ~3 h, then
    `sudo smartctl -a /dev/sdf` shows "completed without error" + attributes
    recorded to the scratch dir.
  - **VM usage measurement** — ✓ pre-measured 2026-12-28 (see live-verified facts):
    `/var` 74G, `/home` 1.8G, `/root` 4K; root fs 346G/491G. No action needed beyond
    noting the numbers in the scratch dir.
  - **Offline copy** (workstation-failure insurance): repo + `melon-bare` key pair
    (and the public key) on a USB stick before cutover. Keep the private key off the
    repo itself.
  - **Sign-offs**: I8 (retention) decided before GATE 2; I5 (VM LUKS passphrase) in
    hand before 2.10.

## Phase 2 — Cutover (one-shot; master rollback = boot the TrueNAS drive)

Owner: `user` executes, `claude` assists. Preconditions: GATE 0 passed, Phase 1 done
(incl. 1.7 sign-offs), I8 decided, reservation-ready router, VM root LUKS passphrase at
hand (I5). The **workstation
(onion) stays up and reachable for the duration** — it is the repo source (2.5), the
iDRAC virtual-media host, the initrd-unlock client, and the shell for all of Phase 2's commands.

- [x] **2.1** Stop the VM + disable autostart: `midclt call vm.update <id> '{"autostart":
  false}'` (record the old value), stop it, confirm `status: STOPPED`. Re-run the 0.2
  config backup (final state — prefix the NAS host, download promptly). *Rollback: restart the VM — nothing else changed.*
- [x] **2.2** Shut down TrueNAS (`poweroff`; do **not** export the pool — `-f`/hostid
  covers import). **Verify** the box is off. *Rollback: power back on — TrueNAS resumes.*
- [x] **2.3** Boot the NixOS installer via **iDRAC virtual media** (I4). **First check:
  `ls /sys/firmware/efi` succeeds** — if the T430 boots legacy BIOS, stop and re-plan
  2.4 (GRUB + BIOS boot partition instead of systemd-boot/ESP; the live recon says
  UEFI, so this should not fire). Identify the new drive **by serial**
  (`ls -l /dev/disk/by-id`) and cross-check every other disk against the 0.1 topology
  — **record the cross-check output to the workstation scratch dir**.
  `passwd root` on the installer (**required** — the installer's sshd enables root
  login but never permits an *empty* password; the 2.5 push depends on it).
  Note the NIC MAC (`ip link`) → user adds the router DHCP reservation (MAC →
  `10.8.8.140`) **on radish** (the UDM Pro Max's Network app — not the decommissioned
  TrueNAS controller; router lease-DNS `melon` then tracks the new MAC automatically).
  The installer's lease predates the reservation — **restart the installer's
  networking** (`systemctl restart NetworkManager`) after the reservation and confirm
  `ip addr` shows `.140` before 2.5.
  **Verify**: pool disks + new drive unambiguous; reservation live; `.140` confirmed.
- [x] **2.4** Partition + LUKS the new drive (GPT, ESP 1 GiB, LUKS-ext4 root).
  **Second independent confirmation immediately before `parted`**: re-read the
  target's serial/model/capacity, confirm its partition table is the expected
  leftover from 1.6 (or blank) — never a pool disk — and that no pool-member serial
  matches; save the output to the scratch dir. Hard stop if anything is ambiguous.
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
  iDRAC console is only the Phase 2 shell, never the unlock surface. Accept the
  initrd sshd's fingerprint at the first unlock — it equals the system's (melon-bare).
- [x] **2.5** Prepare the flake. Host labels: **[W]** = workstation, **[I]** = installer.
  **[W]** (the installer's sshd accepts root **with the password set at 2.3**, so
  push rather than pull): `rsync -a /home/daniel/repos/nixos/ root@10.8.8.140:/tmp/repo/` — keep
  `.git`: a plain-path flake includes untracked files (the hide-untracked trap is
  `git+file:` paths only), and the history lets melon's git-based deploy flow survive.
  **[W]** `scp melon-bare melon-bare.pub root@10.8.8.140:` — the keys exist only on
  the workstation.
  **[I]** Replace **two** files in `/tmp/repo/hosts/melon/` — facter.json alone can't
  fix `configuration.nix`'s import of the old `hardware-configuration.nix`, which
  pins the qemu-guest profile, the virtio initrd modules, and the old LUKS/ESP
  by-uuid devices:
  - `nixos-generate-config --root /mnt` (edit to the LUKS/ESP layout) → write over
    `hardware-configuration.nix`. **Glance for `swapDevices`** — none are expected:
    SCALE 25.10 creates no swap partitions on data disks (dropped in 24.10) and the
    generator only reads `/proc/swaps`; keep the glance as insurance — any entry
    would fight the 64 GiB swapfile (`configuration.nix:21-26`).
  - `nix run --option experimental-features 'nix-command flakes'
    github:NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277#nixos-facter -- -o
    facter.json` → copy into `/tmp/repo/hosts/melon/`.
  **[I]** Pre-seed the host key (**required**: agenix decrypts at first boot before
  sshd-keygen runs; sshd-keygen only fills *missing* keys, so the preseed is safe):
  ```bash
  mkdir -p /mnt/etc/ssh && chmod 755 /mnt/etc/ssh
  install -m 0600 /root/melon-bare     /mnt/etc/ssh/ssh_host_ed25519_key
  install -m 0644 /root/melon-bare.pub /mnt/etc/ssh/ssh_host_ed25519_key.pub
  install -m 0644 /root/melon-bare     /mnt/etc/melon-bare
  #   /mnt/etc/melon-bare is the installed system's copy (initrd-ssh hostKeys source
  #   for post-cutover builds on melon — 1.5); it must survive the install AND the
  #   2.10 /root rsync (which merges, never deletes — safe).
  install -m 0644 /root/melon-bare     /etc/melon-bare
  #   the INSTALLER itself builds the flake at 2.6 (nixos-install) and the
  #   initrd-ssh hostKeys path is read at build time, so the installer's own
  #   /etc/melon-bare must exist first. The installer's /etc is a tmpfs — it
  #   dies at reboot, harmless.
  ```
  **Verify**: facter.json shows real hardware; the new hardware-configuration.nix has
  no `qemu-guest` import and no swap devices; key perms correct. (The replaced
  hardware-configuration.nix rides in the working tree and gets committed at 3.7.)
  **Mid-cutover config fixes**: git.lc.brotherwolf.ca **is** melon, so it is offline
  from 2.2 until first boot — the normal edit→push→pull loop cannot run mid-cutover.
  If a config fix is needed while melon is down: rsync the workstation working tree
  over (2.5 pattern), or pull from the GitHub mirror
  `github.com/Daniel-W-Innes/nixos` (make sure it's pushed up to date **before**
  2.2). After cutover the normal flow resumes unchanged — same IP, forgejo data
  lifted with `/var/lib/forgejo`.
- [x] **2.6** Install: `nixos-install --flake /tmp/repo#melon` — **no password
  flag**: the 26.05 script's default is to prompt for the root password, and the
  only flag that exists is the negative `--no-root-password`/`--no-root-passwd`
  (there is no `--root-passwd`; verified live 2026-12-28). Do **not** use the
  negative flag — it leaves `root:!:` in `/etc/shadow` and rescue's
  `systemd-sulogin-shell` exits "root account is locked". The password set at the
  prompt is what 2.7's rescue console asks for. `/tmp` is the installer's tmpfs — it dies at
  reboot, so park the repo on the new root now:
  `mkdir -p /mnt/home/daniel && cp -a /tmp/repo /mnt/home/daniel/repos/nixos` then
  `nixos-enter --root /mnt -c 'chown -R daniel:users /home/daniel/repos'`
  (the installer's own `/etc/passwd` has no `daniel` — plain `chown` fails;
  nixos-enter resolves names against the target).
  **Verify**: completes; bootloader on the new ESP; repo present on `/mnt`. *Rollback: reboot → TrueNAS.*
- [x] **2.7** First boot: **one-time boot override** (F11 or iDRAC) to the new drive
  before rebooting out of the installer — the *persistent* firmware boot order stays
  on the TrueNAS drive, which is exactly what makes rollback a plain reboot. Unlock
  from the workstation over initrd ssh (accept the fingerprint once), then boot into
  **rescue** (stops services racing the mounts). The cutover commit enables the
  boot editor (1.5) — press `e` at the boot menu, append
  `systemd.unit=rescue.target`, boot. This and
  2.8–2.10 are **iDRAC-console sessions as root** (the cutover password from 2.6):
  rescue has no network and no sshd, and the fresh system has no authorized_keys yet
  (activation hasn't run). For the reservation check: `systemctl start NetworkManager`,
  then `ip addr` → `10.8.8.140`.
  **Verify**: boot OK; address is `10.8.8.140`.
  *Rollback: power off → boot TrueNAS (persistent order) → start VM by hand.*
- [x] **2.8** Import the pool + baseline snapshots (all in rescue):
  ```bash
  zpool import                       # LISTS only — verify the guid matches the 0.1
                                     # record and all four member disks are present;
                                     # do NOT import boot-pool (old boot drive)
  zpool import -N main               # succeeds without -f if hostId matches SCALE's
  zpool import -f -N main            # -f fallback only — investigate the reason first
  zpool status                       # ONLINE, no errors
  zfs snapshot -r main@migration-pre
  zfs set com.sun:auto-snapshot=true main   # inheritable; NixOS autoSnapshot needs it
  zpool scrub main                 # integrity check — budget 8–24 h on ~36 TiB raidz1
  ```
  **Verify**: scrub completes clean (`zpool status` after); `com.sun:auto-snapshot`
  inherited `true` on `main`. The snapshot was taken first, so 2.9/2.10 may proceed
  while the scrub runs in the background — **accepted risk** (see above); GATE 2
  still requires it clean.
- [x] **2.9** Remap datasets (**no renames during cutover** — keeps rollback simple).
  ACL change — **test on clones first**, all three datasets (a clone does not
  auto-mount; give each a dedicated mountpoint):
  ```bash
  zfs snapshot main/Storage/Apps/Arr@pre-acl-change
  zfs snapshot main/Storage/Apps/Calibre@pre-acl-change
  zfs snapshot main/Storage/Apps/Immich/data@pre-acl-change
  # per dataset: clone → dedicated mountpoint → mount → property flip → probes:
  zfs clone main/Storage/Apps/Arr@pre-acl-change main/acl-test
  zfs set mountpoint=/mnt/acl-test main/acl-test
  zfs mount main/acl-test
  zfs set acltype=posix aclmode=discard aclinherit=discard main/acl-test
  #   chown/chmod a few files on the clone, read them back as 990/987 → then:
  zfs unmount main/acl-test && zfs destroy main/acl-test
  #   (repeat for the Calibre and Immich/data clones — same property transition)
  ```
  Then (pool imported with `-N`, nothing mounted yet — clean; **`zfs set mountpoint`
  auto-mounts** an unmounted dataset, there is no separate `zfs mount` step):
  ```bash
  # Immich — real dataset, one-liner:
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Immich/data
  zfs set mountpoint=/mnt/immich main/Storage/Apps/Immich/data
  # Media — the mountpoint change mounts the Arr dataset, then shuffle media/ up (instant, same fs):
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Arr
  zfs set mountpoint=/mnt/media main/Storage/Apps/Arr
  ls -la /mnt/media/media                     # pre-check: a dotfile breaks the rmdir
  mv /mnt/media/media/* /mnt/media/ && rmdir /mnt/media/media
  mkdir /mnt/media/.truenas-app
  for d in configs logs server temp; do [ -d "/mnt/media/$d" ] && mv "/mnt/media/$d" /mnt/media/.truenas-app/; done
  #   (nothing deleted — TrueNAS app data preserved for the future Borg backup)
  # References — same pattern:
  zfs set acltype=posix aclmode=discard aclinherit=discard main/Storage/Apps/Calibre
  zfs set mountpoint=/mnt/references main/Storage/Apps/Calibre
  ls -la /mnt/references/ReferencesV2         # pre-check for dotfiles
  mv /mnt/references/ReferencesV2/* /mnt/references/ && rmdir /mnt/references/ReferencesV2
  mkdir /mnt/references/.truenas-app
  for f in .stfolder accumulated_most_frequent_nouns.csv enf_export_bad_words.txt; do
    [ -e "/mnt/references/$f" ] && mv "/mnt/references/$f" /mnt/references/.truenas-app/; done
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
  **Per-dataset transactions + manifests** (the rollback runbook consumes these):
  treat Arr, Calibre, Immich as separate checkpoints. Before each shuffle, record the
  source's entries to `/root/migration-scratch/` —
  `find <src> -mindepth 1 -maxdepth 1 -printf '%y %f\n' | sort` (`find` includes
  dotfiles; the `mv` globs don't — every listed entry must be moved or documented
  before `rmdir`). After each move, verify the destination before starting the next
  dataset. No child datasets live inside the shuffle dirs (live-verified 2026-12-28),
  so `mv` cannot hit an EBUSY mounted child.
  **SMB consequence — the rollback contract**: after `aclmode=discard` + the `o-rwx`
  chmod, the TrueNAS SMB users (uids in the 0.3 record) become "other" and lose
  server-side access. That is the intended NixOS state. Rollback restores it with a
  `chmod -R a+rX` (or a full `zfs rollback` to the pre-acl-change snapshots — note
  that discards everything written to the dataset since).
  **Verify**: `df -h` shows the three mountpoints; spot-read each consumer's dirs:
  `setpriv --reuid=979 --regid=987 --clear-groups ls /mnt/immich`, and the same for
  990/987 on media/references and 70/987 on downloads (`sudo -u` takes a name, and
  the dynamic uids don't exist on this system yet). Consumer set (review-verified,
  all gid 987): transmission 70:987 (`group = "media"` in arr.nix is load-bearing),
  navidrome/jellyfin/arr stack, immich 979:987, bookorbit 990:987.
- [x] **2.10** Lift the VM state (zvol confirmed in recon). **The zvol is partitioned**
  — the LUKS header is on partition 2, not offset 0:
  ```bash
  cryptsetup luksOpen /dev/zvol/main/Storage/VMs/Melon-d6vpjk-part2 melon-old  # passphrase (I5)
  #   (or /dev/disk/by-uuid/1021daf9-b360-4497-a85d-c2b893abe079 — self-identifying)
  mount -o ro /dev/mapper/melon-old /mnt/melon-old
  rsync -aHAX --numeric-ids --exclude=/lib/swapfile /mnt/melon-old/var/ /var/
  #   (anchored excludes match relative to the transfer root var/ — so the pattern
  #    is /lib/swapfile; a /var/lib/swapfile pattern never matches anything. The
  #    swapfile is 64 GiB and recreated by the config — copying it is pure waste.)
  rsync -aHAX --numeric-ids --exclude=/daniel/repos /mnt/melon-old/home/ /home/
  #   (without the exclude, the VM's clone — currently on branch tandoor — replaces
  #    the parked cutover repo, since rsync copies whenever size OR mtime differs.)
  rsync -aHAX --numeric-ids /mnt/melon-old/root/ /root/
  #   (merges — /etc/melon-bare from 2.5 survives: no --delete)
  rsync -aHAX --numeric-ids --exclude=/media --exclude=/immich --exclude=/references \
        /mnt/melon-old/mnt/ /mnt/          # catches /mnt/archive-box and stragglers
  ```
  The `/var` lift is the big one — but **measured 2026-12-28: 74G** (`/home` 1.8G,
  `/root` 4K), onto a ~1.8T partition: free space is not a constraint (the
  Prometheus TSDB's 5TB retention cap never materializes on the 500G zvol). Only
  var/home/root/mnt are ever sources — /nix, /boot, /dev, /proc, /sys, /run are
  untouched by design, and `/var/lib/nixos/uid-map` **must** come over: it pins the
  dynamic uids 979/990 that 2.9's chown used. Budget hours for /var; the whole
  cutover realistically spans 1–2 days including the 2.8 scrub.
  Repo: already parked at `/home/daniel/repos/nixos` by 2.6 (carries `.git`, so the
  `git pull` + switch deploy flow works unchanged).
  **Verify**: `du -s` source vs target roughly matches; re-run each rsync with
  `--dry-run --itemize-changes` — expect no output except benign runtime diffs
  (NetworkManager leases, logs); investigate anything under
  `/var/lib/{forgejo,prometheus,loki,influxdb,traefik,uptime-kuma}`;
  `/var/lib/nixos/uid-map` present; `setpriv --reuid=990 --regid=987 --clear-groups
  ls /mnt/media` reads data; `git -C /home/daniel/repos/nixos log -1 --oneline` shows
  the cutover commit and `git status` the expected uncommitted edits (the parked
  repo survived — B3 gate).
- [x] **2.11** Enable auto-import + clean reboot: uncomment
  `boot.zfs.extraPools = [ "main" ]` in `~/repos/nixos`, then
  `nixos-rebuild switch --flake ~/repos/nixos#melon` and `reboot` (normal boot;
  unlock from the workstation ssh prompt — same fingerprint as before).
  From here the workstation shell returns: `ssh melon` works (daniel's keys are now
  in place — activation ran at switch) — accept the new host fingerprint once.
  **Verify**: `zpool list` shows the pool imported by `zfs-import-main.service`;
  datasets mounted — and mounted as **zfs**, not root-fs stand-ins:
  `findmnt -t zfs /mnt/media /mnt/references /mnt/immich` all report; `systemctl
  --failed` empty.
  ⛔ **GATE 2**: user confirms the box is stable before decommissioning begins.
- [x] **2.12** Service verification checklist (sign-off):
  Verified 2026-12-30 after the recovery pass (see execution log). Exception:
  `pia-port-forward` — pre-existing SAN mismatch on the tunnel gateway's :19999
  cert, predates the cutover (issue 20). `lidarr-search-drip`'s 12:17 run failed
  with exit 28 (timeout against slow lidarr queue pages, not auth) — next run
  should pass; lidarr's exportarr target shows `up=0`. The `scrape_timeout =
  "60s"` edit deployed 2026-12-30 but is not sufficient: the queue is ~135 pages
  and a full sweep takes ~10 min (2026-11-02 class, `docs/debug/lidarr.md`) — no
  timeout can complete. Lidarr is otherwise healthy (7 lock errors/h vs 420+ in
  the storm; ESTAB 61 vs 315; RSS 3.6G vs 16G) and draining its post-migration
  import backlog; the target is expected to go green as the queue shrinks.
  Carried as an exception like pia-port-forward.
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
    prometheus); clean up to the real NIC name in Phase 3 (3.9)
  - zfs timers present: `systemctl list-timers | grep -i zfs` shows scrub plus **all
    five** autoSnapshot timers (daily active; the rest keep=0 — five timers is
    expected, not a failure); after 24 h the first `zfs-auto-snap_daily-*` snapshot
    exists on `main` (`zfs list -t snapshot main | grep zfs-auto-snap`)
  - smartd green with real disks: `smartd -q showtests` confirms the S/L alternation
    parses (`-q nodev0` is gone in this commit)
  - network recovery proven **independently at both stages**: 2.7 = normal-boot
    network + reservation; the 2.11 reboot = initrd network + ssh unlock (I10 test);
    post-boot ssh = activation
  - initrd ssh unlock proven: the 2.11 reboot was unlocked from the workstation ssh
    prompt (I10 test); the initrd fingerprint = the system's (melon-bare)
  - `nixos-rebuild dry-build` OK; CI passes on melon again; unpoller still polls radish
    (UDM Pro Max) — unchanged
  ⛔ **GATE 2.12**: full checklist green — this sign-off **starts the I8 retention
  clock** (3.4/3.6/3.8 only run after it elapses).

## Phase 3 — Decommission & handoff (after GATE 2.12)

Scope note (user decision, 2026-12-20): **no TrueNAS data is deleted in this project.**
Decommissioned software (tdarr, HAOS, copyparty, radish, the stopped NIXOS VM, all app
stores) simply stops running; its datasets stay untouched on `main` for a future
Borg-backup transition (out of scope). Interim recovery until then: the new OS drive is
a single point of failure — the rebuild path is the flake + agenix + a fresh install
(2.4–2.6 pattern); persistent state on the root drive is unprotected until the Borg
transition lands (accepted risk, see above).

Owner: `both`.

- [ ] **3.1** Retire uptime-kuma monitors targeting decommissioned pumpkin services
  (copyparty, smokeping/iPerf3, SMB checks) — the monitor list lives in uptime-kuma's
  state DB, not the flake, so it survives the lift. **Do this right after GATE 2.12**
  — pumpkin is dark from the cutover, so these monitors alert for the whole
  retention window otherwise.
- [ ] **3.2** Record the dataset inventory for handoff: `zfs list -r main` saved to the
  migration scratch dir (the future Borg backup consumes this list; 3.8 consumes it
  for the canmount target selection).
- [ ] **3.3** Keep the VM zvol `main/Storage/VMs/Melon-d6vpjk` and the TrueNAS boot drive
  until the agreed retention period (I8, clock = GATE 2.12 sign-off) elapses — the
  rollback path stays alive.
- [ ] **3.4** After retention: remove the old melon host key from
  `secrets/secrets.nix` `systems`; `agenix -r`; switch. (Not before — the VM may still be
  rolled back to.)
- [ ] **3.5** Verify `zpool get failmode main` is `wait` (already set — no change needed).
- [ ] **3.6** Repurpose/remove the TrueNAS boot drive (user's call; closes the rollback
  window). Optionally `passwd -l root` on melon now that the rescue window is closed.
- [ ] **3.7** Docs: update `docs/debug.md` topology (drop the pumpkin row only — radish
  stays, it's the UDM Pro Max) plus the pumpkin mentions in `CLAUDE.md:17`,
  `docs/debug.md:11`, `docs/debug/transmission.md:12-13`, `docs/debug/known-noise.md:16`,
  `docs/debug/planned-fixes.md:10`, `docs/debug/lidarr.md:9`,
  `docs/debug/worked-example.md:9` (the arr.nix CIFS/pumpkin comments were
  fixed in the 1.5 commit). Mark
  this plan done; commit (including the replaced
  `hosts/melon/hardware-configuration.nix` + facter.json from 2.5).
- [ ] **3.8** After the retention period (3.3) elapses, on `main`:
  - `zfs set canmount=off` the decommissioned TrueNAS datasets (`main/.system`,
    `main/ix-applications`, `main/ix-apps`, `main/.ix-virt`, stopped-VM/app datasets)
    — take the **exact target list from the 3.2 inventory** (review it first,
    include nested datasets), and record each target's original `canmount` value.
    They stay on disk (no deletion) but stop mounting at every boot. The rollback
    runbook carries the reverse step.
  - `zfs set com.sun:auto-snapshot=false` on the VM zvol and the decommissioned
    volumes (zfstools snapshots volumes too — the zvol has been getting daily
    snapshots since 2.8).
  - Destroy the TrueNAS-era `auto-*` snapshots — zfstools prunes only its own
    `zfs-auto-snap_*` prefix, so they'd accumulate forever — **keeping**
    `migration-pre` and the three `pre-acl-change` snapshots.
- [ ] **3.9** Repo hygiene: dispose of the dead module `generic/autoUpgrade.nix`
  (sets a daily self-rebuild from the GitHub mirror but is **not imported** —
  either wire it up deliberately or delete the file; an operator reading it
  assumes auto-updates run; `generic/server/calibre.nix` was deleted in 1.5);
  restore `boot.loader.systemd-boot.editor = false` (the 1.5 cutover flip);
  clean up the `prometheus.nix` `firewallFilter -i enp8s0` to the real NIC name.

## Rollback runbook (any point while the rollback path is alive)

1. Power off; the **persistent** firmware boot order still points at the TrueNAS
   drive (2.7's override was one-time) — boot it (or select it in the BIOS boot menu).
2. TrueNAS boots; middleware re-imports the pool (it force-imports routinely).
3. If SMB shares fail (we changed mountpoints/shuffled dirs/ACLs): from the TrueNAS shell:
   ```bash
   # restore original mountpoints. `zfs inherit` goes through the same
   # unmount/remount changelist path as `zfs set mountpoint`, so the datasets
   # self-remount at their TrueNAS locations. Verify each afterwards; if any stays
   # at the migrated path, unmount it (zfs-unmount takes ONE filesystem per call)
   # and then `zfs mount -a`:
   zfs inherit mountpoint main/Storage/Apps/Arr
   zfs inherit mountpoint main/Storage/Apps/Calibre
   zfs inherit mountpoint main/Storage/Apps/Immich/data
   zfs get mountpoint main/Storage/Apps/Arr main/Storage/Apps/Calibre main/Storage/Apps/Immich/data
   # reverse the in-dataset shuffles (all instant renames). Cross-check against the
   # 2.9 manifests in /root/migration-scratch (from the NixOS root) — the lists
   # below are the expected content, the manifests are authoritative:
   mkdir -p /mnt/main/Storage/Apps/Arr/media
   mv /mnt/main/Storage/Apps/Arr/{books,clamav,downloads,movies,music,music_clean,old_music,tv} \
      /mnt/main/Storage/Apps/Arr/media/
   mv /mnt/main/Storage/Apps/Arr/.truenas-app/* /mnt/main/Storage/Apps/Arr/ 2>/dev/null
   rmdir /mnt/main/Storage/Apps/Arr/.truenas-app
   mkdir -p /mnt/main/Storage/Apps/Calibre/ReferencesV2
   find /mnt/main/Storage/Apps/Calibre -maxdepth 1 -mindepth 1 \
      ! -name config ! -name ReferencesV2 \
      -exec mv {} /mnt/main/Storage/Apps/Calibre/ReferencesV2/ \;
   mv /mnt/main/Storage/Apps/Calibre/ReferencesV2/.truenas-app \
      /mnt/main/Storage/Apps/Calibre/ 2>/dev/null
   #   (`config` is a separate dataset whose mountpoint never changed.)
   # restore SMB server-side access: after aclmode=discard + the o-rwx chmod the
   # TrueNAS SMB users are "other" — make the trees readable again. (For a full
   # state reversal instead, zfs rollback each dataset to its pre-acl-change
   # snapshot — note that discards everything written since the snapshot):
   chmod -R a+rX /mnt/main/Storage/Apps/Arr /mnt/main/Storage/Apps/Calibre \
      /mnt/main/Storage/Apps/Immich/data
   # if 3.8 already ran: zfs inherit canmount main/.system main/ix-applications main/ix-apps main/.ix-virt
   ```
4. Start the melon VM by hand (autostart was disabled at 2.1): UI or
   `midclt call vm.start <id>`; **restore the recorded autostart value** if the
   rollback is permanent. The VM boots its unchanged config and CIFS mounts —
   confirm the three mountpoints list data from inside the VM.

## Verified facts (why the plan does what it does)

| Fact | Consequence |
|---|---|
| SCALE 25.10.7 = TrueNAS-fork OpenZFS **2.3.9**; pinned nixpkgs zfs **2.4.4** (superset) | import rw is safe; never `zpool upgrade` |
| SCALE clean shutdown does **not** export pools | `-f` import or matching `networking.hostId` |
| SMB datasets: `aclmode=restricted` → **chmod** EPERM on ZFS ACLs (chown has no EPERM check in 2.4.4) | `aclmode=discard` before the permission pass; clone-test gate |
| zfs 2.4.4 supports kernels ≤ 7.2; `min.nix:11` sets `linuxPackages_latest` (7.3.7) for **all** hosts via a plain (non-`mkDefault`) `mkMerge` definition | zfs.nix must use `lib.mkForce pkgs.linuxPackages` — `mkDefault` silently loses |
| `min.nix:16` sets `systemd-boot.editor = false` — no `e` at boot; rescue has no network/sshd; activation hasn't run at first boot | 1.5 adds a rescue entry; 2.7–2.10 are iDRAC-console sessions; ssh returns at 2.11 |
| The VM's virtio disk is GPT-partitioned (ESP + LUKS) | 2.10 opens `…-part2` (or the LUKS by-uuid), not the raw zvol |
| `services.zfs.autoSnapshot` snapshots nothing without `com.sun:auto-snapshot=true`; enabling it creates **all five** timers (`keep=0` skips creation, cleanup still runs) | `zfs set` at 2.8; explicit counts in 1.5; five timers expected at 2.12 |
| NixOS 26.05 boot import: only `fileSystems` (fsType=zfs) + `boot.zfs.extraPools` (upstream cache/scan units deleted) | stage `extraPools` until 2.11 |
| `boot.zfs.enabled` is a derived flag; module asserts `networking.hostId` | enable via `boot.supportedFilesystems = [ "zfs" ]` + set hostId |
| `nixos-install --flake` runs no activation; agenix re-runs its early-boot activationScripts chain at **every** boot; sshd-keygen only fills *missing* keys | pre-seed the host key at `/mnt/etc/ssh/` |
| `nixos-facter` is not on the installer ISO; `git+file:` flake paths hide untracked files (plain paths don't) | `nix run` from pinned nixpkgs; use a plain-path flake and copy the repo **with** `.git` |
| VM disk is a zvol **or** a raw file (`vm.device.query` is ground truth) | 2.10 covers both |
| `zpool import` with no args only *lists* pools | 2.8 imports with `zpool import -N main` |
| Installer sshd enables root login but `PermitEmptyPasswords` stays default `no` | 2.3 sets a root password before the 2.5 push |
| `--no-root-password` leaves `root:!:` — rescue's sulogin exits "root account is locked"; there is **no** `--root-passwd` flag in 26.05 (the default prompts for the password) | 2.6 runs with no password flag; the prompted password unlocks 2.7's rescue console |
| rsync anchored excludes match relative to the **transfer root** | `/lib/swapfile` for the `var/` copy, `/daniel/repos` for the `home/` copy |
| `zfs set mountpoint` auto-mounts an unmounted dataset (`canmount=on`); `zfs clone` does not auto-mount | 2.9 has no explicit `zfs mount`; clones get dedicated mountpoints |
| initrd-ssh asserts `hostKeys != []` (unless `ignoreEmptyHostKeys`); key files go through `boot.initrd.secrets`; systemd-boot supports initrd secrets → the initrdSecrets script appends them at **bootloader-install time** (the script embeds the literal source path — verified: the disk-image VM fails with `cp: cannot stat '/etc/melon-bare'`) | 1.5 sets `hostKeys = [ /etc/melon-bare ]`; the key must exist on every machine that **installs the bootloader** (installer 2.6; melon for every switch — 1.4/2.5), 0644 so non-root builders can read it too; the vm-test harness disables initrd-ssh (`tests/vm-test-module.nix`) — its guest installs the bootloader without the file. Upstream quirk (verified live 2.6): `initrdKeyPath` drops the basename's first character (store-hash hack), so the key rides as `/etc/ssh/elon-bare` in the initrd, and the appended secrets cpio is zstd-compressed — grep on the ESP initrd finds neither the name nor the content |
| zfstools prunes only its own `zfs-auto-snap_*` prefix; TrueNAS `auto-*` snapshots never expire on NixOS | 3.8 destroys them post-retention |
| Melon's `/boot` is `fmask=0077,dmask=0077` (root-only) but the initrd is also a world-readable **store path** | the initrd key-exposure analysis holds regardless of ESP perms |

## References

- [TrueNAS middleware @ release/25.10.10](https://github.com/truenas/middleware/tree/release/25.10.10)
- [TrueNAS API v25.10](https://api.truenas.com/v25.10/)
- [nixpkgs zfs.nix @ 3c1b4ae](https://raw.githubusercontent.com/NixOS/nixpkgs/3c1b4aef12b6d7161428c0a4caf721a9ebc69277/nixos/modules/tasks/filesystems/zfs.nix)
- [zpool-import(8)](https://openzfs.github.io/openzfs-docs/man/master/8/zpool-import.8.html) ·
  [zfsprops(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zfsprops.7.html)
- [agenix module](https://github.com/ryantm/agenix/blob/main/modules/age.nix)
- [TrueNAS docs: Import Pool](https://github.com/truenas/documentation/blob/25.10/content/SCALETutorials/Storage/ImportPoolScale.md) ·
  [Permissions/ACL type](https://github.com/truenas/documentation/blob/25.10/content/SCALETutorials/Datasets/PermissionsSCALE.md)
