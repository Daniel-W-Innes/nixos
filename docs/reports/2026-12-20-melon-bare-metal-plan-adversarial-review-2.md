# Adversarial review #2 — docs/melon-bare-metal-plan.md

Date: 2026-12-20. Review of the plan at branch `melon-migration` (commit `58233ba`),
i.e. after review #1's disposition was applied. This review supersedes review #1 where
noted: **four of review #1's accepted fixes are themselves broken** (B1, B2, B4, B5
below), and two of its verified-correct claims were wrong (B6 below, plus its "the
installer's sshd accepts root/no-password" assertion).

**Method**. Three independent verification tracks, unlike review #1's single-repo pass:

1. **Repo state** — every file/line claim in the plan checked against the working tree
   (`generic/`, `hosts/`, `secrets/`, `flake.nix`/`flake.lock`, `.forgejo/`, `tests/`).
2. **TrueNAS/OpenZFS/smartmontools** — claims checked against the actual sources:
   truenas/middleware `release/25.10.10`, openzfs/zfs `zfs-2.4.4` (+ `zfs-2.3.9` spot
   checks), bdrewery/zfstools `v0.3.6`, smartmontools `RELEASE_7_5`,
   truenas/documentation `25.10`.
3. **Pinned nixpkgs** — NixOS-side mechanics checked against
   `3c1b4aef12b6d7161428c0a4caf721a9ebc69277` (verified equal to `flake.lock`):
   `nixos-install.sh`, agenix `60b6a60f` (the repo's locked rev), `initrd-ssh.nix`,
   `initrd-network.nix`, `systemd-boot.nix`, `zfs.nix`, `zfs/2_4.nix`,
   `linux-kernels.nix`, `nixos-generate-config.pl`, `installation-device.nix`,
   `smartd.nix`, `network-interfaces.nix`.

**Verdict**: the architecture remains sound — the hostid/import design, the agenix
pre-seed, the rollback discipline, and the TrueNAS-side facts all verify. But the plan
still contains **8 blockers** — steps that fail, silently no-op, or deploy the wrong
config — and several of them were introduced or endorsed by review #1's fixes.

---

## Blockers

### B1 — 1.1's kernel override cannot work: `lib.mkDefault` loses to `min.nix`'s plain assignment

`generic/min.nix:9-11` is:

```nix
boot = lib.mkMerge [
  { kernelPackages = pkgs.linuxPackages_latest; }
```

A **plain** definition, not `mkDefault`. Plain `=` always beats `mkDefault`, regardless
of import order. So `boot.kernelPackages = lib.mkDefault pkgs.linuxPackages` (plan 1.1,
introduced by review #1's B5 fix) is silently ignored: melon stays on 7.3.7, where zfs
2.4.4 is confirmed `kernelMaxSupportedMajorMinor = "7.2"` and `meta.broken`
(`pkgs/os-specific/linux/zfs/2_4.nix`, `generic.nix` @ pinned rev) — the 1.2 build gate
fails. The default kernel is confirmed 6.18.66, so the target line is right; only the
mechanism is wrong.

Fix: `boot.kernelPackages = lib.mkForce pkgs.linuxPackages;` (or `mkOverride 90`).
No other override exists in the repo (grep-verified), and `nixos-generate-config` never
writes a `kernelPackages` line into `hardware-configuration.nix` (that line is only in
`configuration.nix` and only with `--kernel latest`) — so `mkForce` in zfs.nix alone is
sufficient.

### B2 — 1.5's initrd-ssh snippet fails evaluation: `hostKeys` is mandatory

The pinned `initrd-ssh.nix` asserts `hostKeys != []` unless `ignoreEmptyHostKeys = true`
(warning: "You must now pre-generate the host keys for initrd SSH."). The plan's
`enable` + `authorizedKeys` snippet does not evaluate — the 1.5 build gate catches it,
but the plan doesn't say how to satisfy it, and review #1's H3 fix left this out.

Fix, coherent across install and future rebuilds: in 2.5, install the preseeded key to
the new root's `/root` as well (`install -m 0600 /root/melon-bare /mnt/root/melon-bare`),
and set `boot.initrd.network.ssh.hostKeys = [ "/root/melon-bare" ];`. `hostKeys` files
are copied into the initrd at build time, so this works both for the 2.6 install build
(the key is on the installer at `/root`) and for every post-cutover rebuild (the key
rides the 2.10 `/root` rsync). Pointing at `/etc/ssh/ssh_host_ed25519_key` instead would
embed the *installer's* ephemeral key at 2.6, then melon-bare after cutover — a
fingerprint flip between install and first switch.

Two consequences to record in the plan:

- With `hostKeys` set, the initrd fingerprint is **stable** — without it (or with
  `ignoreEmptyHostKeys = true`), the initrd sshd generates ephemeral keys at every boot
  and the workstation hits a host-key mismatch on **every** unlock, including the 2.12
  I10 test. (If ephemeral keys are preferred: `ssh -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null` from the workstation, documented.)
- Exposure caveat: the key is embedded in the initrd, which is a **Nix store path**
  (world-readable on the ESP, and it would travel with any binary-cache push of the
  closure). For this home setup (no cache push, LUKS root, physical access = game over
  anyway) that's an acceptable, explicit trade-off — say so in the plan.

### B3 — 2.10's `/home` rsync silently reverts the parked cutover repo

The VM's clone lives at `/home/daniel/repos/nixos` (the deploy flow depends on it — it's
why 2.6 parks the repo at the same path). `rsync -aHAX --numeric-ids
/mnt/melon-old/home/ /home/` merges the VM's clone into the parked cutover working tree,
and rsync's quick-check copies whenever size **or mtime** differs — the VM's checkout
mtimes never match onion's working-tree mtimes, so the VM's Phase-1a content overwrites
the 1.5 cutover edits in every tracked file (plus `.git/HEAD`). 2.10's "verify it's
there" passes — the repo *exists*, with the wrong content. 2.11's switch then deploys
1a + `extraPools`: CIFS mounts to a dead pumpkin, no initrd-ssh, no autoScrub/
autoSnapshot, no rescue entry — and the 2.11 reboot unlock falls back to the console.

Fix: add `--exclude=/daniel/repos` to the `/home` rsync, and add to 2.10's verify:
`git -C /home/daniel/repos/nixos log -1 --oneline` shows the cutover commit and
`git status` shows the expected uncommitted edits.

### B4 — 2.10's swapfile exclude is inert

Review #1's H2 added `--exclude=/var/lib/swapfile`, but the source is
`/mnt/melon-old/var/`, so anchored excludes match against `var/`'s *contents* — the
pattern can only match a nonexistent `var/lib/swapfile` under the transfer root. The
64 GiB swapfile (`hosts/melon/configuration.nix:23`, confirmed) is rsynced as a
non-sparse 64 GiB copy (hours of transfer, 64 GiB of dead weight on the new root).

Fix: `--exclude=/lib/swapfile`.

### B5 — 2.7's rescue shell will refuse root: `--no-root-passwd` locks the account

`nixos-install --no-root-passwd` only skips the interactive prompt; with no root
password in the config, `/etc/shadow` gets `root:!:` (locked). Rescue runs
`systemd-sulogin-shell` → sulogin exits with "root account is locked" — the console
root shell that 2.7–2.10 depend on never drops. (Verified in `update-users-groups.pl`,
systemd's `sulogin-shell.c`, util-linux `sulogin.c`.)

Fix (pick one): `nixos-install --root-passwd` at 2.6 (set a cutover password), or add
`SYSTEMD_SULOGIN_FORCE=1` to the rescue entry's options line (verify against the pinned
systemd behavior), or a temporary `users.users.root.initialHashedPassword` in 1.5.

### B6 — 2.5's push flow fails: the installer's sshd does not accept root with an empty password

Verified from the pinned `installation-device.nix`: sshd enabled,
`PermitRootLogin = mkDefault "yes"`, root `initialHashedPassword = ""` — but
`PermitEmptyPasswords` (default `no`) is never overridden, and the profile's own comment
says "To log in over ssh you must set a password for either root or nixos". Review #1's
B3 explicitly asserted the opposite ("the installer's sshd accepts root/no-password");
that assertion is wrong. The 2.5 rsync/scp to `root@10.8.8.140` fails as written.

Fix: at 2.3, on the iDRAC console, `passwd root` on the installer (then push with that
password, or ssh-copy-id once). One line in the plan.

### B7 — 2.8's `zpool import` (no args) only *lists* pools; nothing is imported

`zpool-import(8)`: no-arg usage "Lists pools available to import". The plan's first
line imports nothing, and `zfs snapshot -r main@migration-pre` then fails
("cannot open 'main'"). The `-N` also matters: a plain `zpool import main` mounts every
dataset, contradicting 2.9's "imported with -N, nothing mounted yet" precondition.

Fix: first attempt `zpool import -N main`, fallback `zpool import -f -N main`. The
hostid mechanism itself is verified sound (SCALE does not export on shutdown and
force-imports with `-f` on boot — middleware `ix-shutdown.service` /
`pool_/import_pool.py` — so matching `networking.hostId` is exactly what avoids `-f`).

### B8 — 1.1's smartd directive is triply broken (review #1's M7 fix)

Verified against smartmontools 7.5 source:

1. Two `-s` directives on one line: only the **last** is kept ("ignoring previous Test
   Directive -s") — the SHORT daily test is silently dropped. One alternation is
   required: `-s (S/../.././00|L/../0[1-7]/7/03)`.
2. `[1-7]` can never match: day-of-month is formatted `%02d` ("Do not use a single
   decimal digit or the match will always fail!"). Use `0[1-7]`.
3. 1.3's "confirm smartd stays green on virtio disks" is wrong: smartd scans only
   `/dev/sd*|hd*|nvme*|megaraid` — no `/dev/vd*` — so it finds zero devices and exits
   **17** with the default `-q nodev`; the `Type=notify` unit **fails** on the VM.
   Either add `-q nodev0` to `services.smartd.extraOptions` for the VM phase, or enable
   smartd only in the cutover commit.

Also: the directive belongs in `services.smartd.defaults.autodetected` (the module
writes `DEVICESCAN <defaults.autodetected>`), not in `extraOptions` (CLI flags).

---

## Mediums

### M1 — 2.9's explicit `zfs mount` calls will fail with "already mounted"

`zfs set mountpoint=/mnt/media …` **auto-mounts** an unmounted dataset when
`canmount=on` (libzfs `changelist_postfix` MOUNTPOINT clause, same in 2.3.9). Net
effect: all three datasets *do* end up mounted — including immich, which the plan never
mounts explicitly — so the chown works, but the `mkdir && zfs mount` lines error
(exit 1) mid-run and the comments mislead. Drop the explicit `zfs mount` (or use
`zfs set -u mountpoint=…`). Corollary: the rollback runbook's line-456 comment is wrong
— `zfs inherit mountpoint` goes through the same unmount/remount path, so it
self-remounts; the runbook's outcome is fine, the stated mechanism isn't.

### M2 — TrueNAS-era `auto-*` snapshots accumulate forever

zfstools prunes only its own `zfs-auto-snap_*` prefix (`Zfs::Snapshot.list …
include?(snapshot_prefix_interval(interval))`); TrueNAS's daily pool-wide snapshots
(1-week lifetime) stop expiring the moment TrueNAS stops running, and TrueNAS docs
confirm "Snapshots that match no task naming schema … do not expire automatically."
The plan has no step to remove them — on a pool at 78% this is a slow but real capacity
leak. Add a Phase 3 step: destroy `auto-*` snapshots (keep `migration-pre` and the
pre-acl-change anchors), or set an explicit retention.

### M3 — 2.6's `chown -R daniel:users` fails on the installer

The installer's `/etc/passwd` has no `daniel`, and `chown` resolves names against the
live system — `nixos-install` runs no activation (verified), so `/mnt/etc/passwd` isn't
consulted either. Fix: `nixos-enter --root /mnt -c 'chown -R daniel:users
/home/daniel/repos'` (nixos-enter chroots with the target's nss), or numeric uids after
checking `id daniel` in the enter shell.

### M4 — No boot-device selection after 2.6

The firmware boot order still points at the TrueNAS drive (2.6's own rollback is
"reboot → TrueNAS"). 2.7 needs an explicit step: one-time boot override (F11/iDRAC) to
the new drive before rebooting — otherwise the box boots back into TrueNAS and the plan
stalls confusingly.

### M5 — 2.3's reservation arrives after the installer's lease

The installer DHCPs an address before the radish reservation exists; it won't move to
10.8.8.140 until its lease renews or its network restarts, so 2.5's `root@10.8.8.140`
may be wrong. Add: restart the installer's network after the reservation and confirm
`ip addr` shows .140 before 2.5.

### M6 — 1.5's "0 = off" for autoSnapshot frequencies is wrong

The module creates all five timers when `enable = true` regardless of the counts;
`keep=0` skips snapshot creation but still runs cleanup (prefix-scoped destroy). The
practical effect on a fresh pool is as intended (only daily snapshots), but 2.12's
"only the frequencies enabled in 1.5" timer check will see five timers and "fail". Fix
the rationale and the 2.12 wording. Related, verified: `com.sun:auto-snapshot` is
honored when **inherited** (zfstools lists effective values), so 2.8's single `zfs set`
on `main` is correct — but zfstools also snapshots **volumes**
(`type == "volume"` passes the mounted check), so the VM zvol and `.ix-virt` will get
daily snapshots too. Harmless while decommissioned; optionally set the property `false`
on the zvol.

---

## Nits

- **0.2/2.1** — `core.download` returns a *relative* `/_download/<id>?auth_token=…`
  URL (300 s token; with `buffered=False` the job blocks until the client downloads it
  or 60 s elapse). Prefix the NAS host in the `curl`; download promptly.
- **2.8** — the import listing will also show `boot-pool` (the old boot drive is still
  installed); add "do not import boot-pool".
- **2.9** — the clone test as written never mounts the clone: `zfs clone` doesn't
  auto-mount, and the plan's chown/chmod probe runs against an unspecified path. Add
  `mkdir -p /mnt/main/Storage/Apps/acl-test && zfs mount main/acl-test` before the probe
  (the clone inherits Arr's default mountpoint), unmount + destroy after.
- **2.9/rollback** — the `media/` and `ReferencesV2/` shuffles assume their contents
  are plain dirs; if any child *dataset* is mounted inside, `mv` fails EBUSY mid-shuffle.
  Confirm from the 0.1 `zfs list -r` scratch output; add to GATE 0. Also: shell globs
  skip hidden files — the `ls -la` pre-checks exist, but make the rule explicit
  ("dotfiles handled or documented before `rmdir`").
- **Rollback runbook** — (a) the Calibre `find … -exec mv` will attempt
  `mv ReferencesV2 ReferencesV2/` (self-move error) because `mkdir ReferencesV2`
  precedes the find; add `! -name ReferencesV2`. (b) `zfs unmount a b c` — the
  zfs-unmount(8) synopsis takes one filesystem or `-a`; split into three calls.
  (c) The "unmount first or mount -a skips them" comment is doubly stale given
  `zfs inherit` self-remounts (M1).
- **Rescue entry (1.5)** — `extraEntries` requires explicit `linux`/`initrd` paths
  (version-specific), so the entry goes stale after the first kernel update. Fine for a
  cutover tool; delete it afterward or prefer `editor = true`.
- **2.5** — the "strip swapDevices" rationale is stale: SCALE 25.10 creates no swap
  partitions on data disks (single `BF01` partition; the legacy 2 GiB swap was dropped
  in 24.10), and the generator only reads `/proc/swaps` (active swaps). Keep the glance
  as insurance; fix the reason.
- **2.10** — add a free-space gate: record `du -xsh /var /home /root` on the VM (and
  `df -h /`) before Phase 2 and confirm the total fits the 2 TB target with headroom;
  the plan's "Prometheus TSDB up to ~5 TB retention" phrasing invites a misread — /var
  is bounded by the 500G zvol, but the plan should say the measured number.
- **2.3/2.4** — save the output of the serial cross-check (the global rule says match
  against the topology record; also *record* the confirmation in the scratch dir).
- **Facts table** — (a) "chmod/chown EPERM": in 2.4.4 only chmod is gated under
  `restricted`; chown has no EPERM check. (b) "agenix decrypts at first boot before
  sshd-keygen runs": the mechanism is the early-boot activationScripts chain
  (`agenixNewGeneration → agenixInstall → users → agenixChown → agenix`, re-run at
  every boot — verified against agenix `60b6a60f`); sshd-keygen only fills *missing*
  keys, so the preseed is safe. The preseed remains required and correct; the rationale
  wording just needs fixing.
- **I3** — references a "Phase 1.7" that no longer exists (the phase list ends at 1.6);
  point it at the actual step.
- **3.6** — `arr.nix:256` says "CIFS" not "pumpkin" (only `:268` says pumpkin); the
  copyparty scrape job being removed is at `visibility.nix:782-794` (uncited, but
  semantically covered by 1.5).
- **3.7** — uptime-kuma monitor retirement sits in Phase 3, so copyparty/SMB monitors
  alert throughout the retention window; consider retiring them right after GATE 2.12.

---

## Verified correct (so the good parts get credit)

- Hostid design: SCALE never exports on shutdown (`ix-shutdown.service`, lifecycle
  source) and force-imports on boot (`ix-zfs.service` → `pool.import_on_boot` with
  `-f`), so matching `networking.hostId = "5cdd15a7"` (8-hex-char validation confirmed)
  is exactly what avoids `-f`; rollback's "middleware re-imports" claim holds.
- `cryptsetup luksOpen …/Melon-d6vpjk-part2` is valid: OpenZFS udev rules
  (`zvol_id`) create `-partN` symlinks for partitioned zvols.
- ACL plan: `acltype=posix` on an NFSv4 dataset is permitted; under `aclmode=discard`
  chmod strips native ACEs and rewrites mode-derived ones; the clone-test gate is the
  right shape (needs M-1's explicit mount).
- ZFS 2.3.9 → 2.4.4: rw import is safe, features never auto-activate on import
  (`zpool upgrade` is the only activation path), 2.4.4 is a strict superset.
- `nixos-install --flake` runs no activation (only `switch-to-configuration boot`) —
  the facts table is right.
- `nixos-facter -o facter.json` exists at the pinned rev (0.4.4); `facter.json` wiring
  via `config.facter.reportPath` (flake.nix:125) is where the 2.5 replacement lands.
- Melon is NetworkManager + DHCP (`generic/min.nix:46-50`, no static config anywhere),
  so the 2.3 reservation flow and 2.7's `systemctl start NetworkManager` are correct.
- `melon-vm-test` check exists (dynamically generated in `tests/vm-test.nix`); flake
  lock rev is exactly `3c1b4ae…`; secrets line numbers (29-32, 49-52) match; unpoller
  targets `https://radish.lc.brotherwolf.ca` (untouched by the migration); no NFS
  leftovers; the pumpkin removal list is complete (plus the copyparty job above).
- `boot.zfs.extraPools` import is idempotent (upstream script no-ops when imported) —
  the 2.11 switch is clean; `zfs-import` is not required in initrd for extraPools.

---

## Cross-check against the parallel review (`…-adversarial-review-gpt.md`)

Where it agrees with this review: initrd-ssh `hostKeys` is missing (its H1 = my B2,
with the key-exposure trade-off now spelled out); `zpool import` lists without
importing (its H4 ⊂ my B7); the rollback `zfs unmount` multi-arg syntax (its C5, adopted
as a nit); the clone test's missing mount (its M1, adopted); the phantom "Phase 1.7"
(its M3, adopted); free-space and pre-partition recording (its H10/H2, adopted as nits).

Where this review has harder evidence than that one: its C1/C2/C4 demand
manifest-driven migration and proof of SMB rollback — with the verified acltype/aclmode
semantics, the pre-change snapshots, and the `zfs inherit` self-remount, the current
clone-test + snapshot + inherit rollback is defensible; adopting manifest recording is
cheap insurance rather than a blocker. Its H5 (no independent backup) and H7
(scrub-before-modify) are real risk-acceptance decisions the plan makes implicitly;
worth one explicit sentence each. Its "NO-GO" verdict does not reflect several
mechanisms this review verified from source (e.g. install-time activation, hostid
import, agenix boot-time materialization).

---

## Sources

- truenas/middleware `release/25.10.10` — `api/v25_10_0/{vm,core,config,smb}.py`,
  `plugins/{vm,config,system/lifecycle,pool_/import_pool,pool_/dataset,disk_/format,
  snapshot,smb}.py`, `debian/debian/ix-shutdown.service`, `ix-zfs.service`
- openzfs/zfs `zfs-2.4.4` — `man/man8/zpool-import.8`, `man/man7/zfsprops.7`,
  `lib/libzfs/libzfs_changelist.c`, `lib/libzfs/libzfs_dataset.c`,
  `module/os/linux/zfs/zfs_vnops_os.c`, `zfs_acl.c`, `udev/rules.d/60-zvol.rules.in`,
  `udev/zvol_id.c`, `cmd/zpool/zpool_main.c`; `zfs-2.3.9` spot checks
- bdrewery/zfstools `v0.3.6` — `lib/zfstools.rb`, `bin/zfs-auto-snapshot`
- smartmontools `RELEASE_7_5` — `smartd.conf.5.in`, `smartd.cpp`, `os_linux.cpp`,
  `utility.cpp`
- truenas/documentation `25.10` — `PeriodicSnapshotTasksScreensSCALE.md`,
  `PermissionsSCALE.md`, `component_versions.yaml`
- nixpkgs `3c1b4aef12b6d7161428c0a4caf721a9ebc69277` — `nixos-install.sh`,
  `installation-device.nix`, `installation-cd-base.nix`, `initrd-ssh.nix`,
  `initrd-network.nix`, `systemd-boot.nix`, `tasks/filesystems/zfs.nix`,
  `services/monitoring/smartd.nix`, `tools/nixos-generate-config.pl`,
  `tasks/network-interfaces.nix`, `pkgs/os-specific/linux/zfs/2_4.nix` + `generic.nix`,
  `pkgs/top-level/linux-kernels.nix`, `pkgs/by-name/ni/nixos-facter/`
- ryantm/agenix `60b6a60f2503f93d131b74c2f7f8600dc6ffbb28` — `modules/age.nix`
- systemd `sulogin-shell.c`; util-linux `login-utils/sulogin.c`
