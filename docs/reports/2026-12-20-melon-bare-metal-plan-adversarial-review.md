# Adversarial review — docs/melon-bare-metal-plan.md

Date: 2026-12-20. Review of the plan at branch `melon-migration` (commit `c5f5f9a`).

**Scope**: every plan claim that is checkable from this repo was verified — flake
config, host config, and the pinned nixpkgs (`3c1b4ae`, which matches
`flake.lock`) module/package sources. TrueNAS-side recon (Phase 0 findings) was
taken as recorded, not independently verified.

**Verdict**: the plan's research is strong — the hostid/import mechanism, the
agenix host-key pre-seed, the idempotent `zfs-import-main` script (verified: it
no-ops when the pool is already imported, so the 2.11 switch is clean), the
DHCP-reservation flow, and the rollback discipline all check out. But there are
**9 blockers** — steps that fail or silently no-op as written — plus several
high-impact gaps the plan's own verify steps won't catch.

---

## Disposition (2026-12-20, plan updated)

- **B1 ACCEPTED** — 2.10 opens `…-part2` / LUKS by-uuid.
- **B2 ACCEPTED** — 1.5 adds a systemd-boot rescue entry (or flips `editor`).
- **B3 ACCEPTED (amended)** — worse than stated: rescue also has no network. 2.7–2.10
  are now explicit iDRAC-console sessions; 2.7 starts NetworkManager for the address
  check; ssh returns at 2.11.
- **B4 ACCEPTED** — `zfs set com.sun:auto-snapshot=true main` at 2.8; frequencies set
  explicitly; scrub/snapshots moved from 1.1 to 1.5 (avoids the weekly failed unit on
  the pool-less VM); timer check at 2.12.
- **B5 ACCEPTED** — zfs.nix overrides `boot.kernelPackages` to the default (6.18) line.
- **B6 ACCEPTED** — repo parked at `/mnt/home/daniel/repos/nixos` at the end of 2.6.
- **B7 REJECTED (premise)** — `generic/autoUpgrade.nix` is **not imported** (whole-repo
  grep: only the file itself; no `nixos-upgrade` unit on the live VM). No daily
  self-rebuild, mirror not load-bearing. Guard note added to the plan instead.
- **B8 ACCEPTED** — 2.5 replaces both `hardware-configuration.nix` (swap devices
  stripped) and facter.json.
- **B9 ACCEPTED** — rollback runbook unmounts before `zfs mount -a`.
- **H1 ACCEPTED** — transmission `UMask = 0002` in 1.5; setgid pass in 2.9; write-path
  test in 2.12; immich tmpfiles 0700 accepted as harmless.
- **H2 ACCEPTED** — scrub budgeted 8–24 h, may overlap 2.9/2.10; swapfile excluded;
  whole cutover budgeted 1–2 days.
- **H3 CLOSED** — user chose **`boot.initrd.network.ssh`** unlock (I10 ✓); config
  added to 1.5, 2.4 note updated, 2.12 gains the unlock test.
- **H4 ACCEPTED** — plan says 3 CIFS; calibre-server dropped from 2.12; dead file
  disposition moved to 3.9.
- **H5 ACCEPTED** — 2.5 commands host-labeled; key files `scp`'d to the installer.
- **H6 ACCEPTED** — 2.3 gates on `ls /sys/firmware/efi` with a legacy-BIOS fallback.
- **M1 ACCEPTED** — per-name guarded moves + `ls -la` pre-checks.
- **M2 CLOSED** — user confirmed nothing outside the repo syncs ReferencesV2
  (leftover marker); 2.9 note updated.
- **M3 ACCEPTED** — `setpriv` verifies; uid-map preservation documented.
- **M4 ACCEPTED** — cleanup to the real NIC name added to Phase 3; 2.12 notes the
  current lo-only behavior.
- **M5 ACCEPTED** — secret names + exact removal sites in 1.5; doc list in 3.6;
  persistence-plan.md does not exist on this branch (3.6 says so).
- **M6 ACCEPTED** — media 990/987 block explicitly kept in 1.5.
- **M7 ACCEPTED** — explicit smartd.conf directives; smartd-on-virtio check at 1.3.
- **M8 ACCEPTED** — 0.6 marked done; GATE 0 line cleaned up.
- **M9 ACCEPTED** — 3.8 `canmount=off` post-retention with runbook reverse step.
- **M10 ACCEPTED** — write-path test in 2.12.

---

## Blockers

### B1 — 2.10's `luksOpen` targets the whole zvol; the VM disk is partitioned

The VM has one virtio disk (`hosts/melon/facter.json:343-369`, `/dev/vda`)
holding both the ESP (`/boot` by-uuid `17C7-0592`,
`hardware-configuration.nix:31-38`) and LUKS (`by-uuid 1021daf9-…`, `:23-29`).
So the LUKS header is on **partition 2 of the zvol**, not offset 0 —
`cryptsetup luksOpen /dev/zvol/main/Storage/VMs/Melon-d6vpjk melon-old` fails
with "not a valid LUKS device".

Fix: open `…/Melon-d6vpjk-part2` (or
`/dev/disk/by-uuid/1021daf9-b360-4497-a85d-c2b893abe079` — self-identifying,
survives regardless of zvol naming).

### B2 — 2.7's rescue boot is impossible: `press e` is disabled

`generic/min.nix:14-18` sets `loader.systemd-boot.editor = false` for every
non-secureBoot host, melon included. systemd-boot's cmdline editor is off —
there is no `e`.

Fix: add a rescue entry to the 1.5 cutover commit via
`boot.loader.systemd-boot.extraEntries` (`options systemd.unit=rescue.target`),
or temporarily flip `editor = true`.

### B3 — rescue has no sshd; Phase 2's "workstation is the shell" claim dies at first boot

`generic/ssh.nix:15-25` sets `PermitRootLogin = no`, password auth off, and no
`wantedBy` override — sshd is `multi-user.target`-bound, so in `rescue.target`
it never starts. 2.7's "accept the fingerprint once on the workstation for
future ssh melon" can't happen until 2.11's normal boot, and 2.8–2.10 are
iDRAC-console-only (or `systemctl start sshd` manually in rescue — daniel's
keys are in `generic/ssh.nix:26-32`, so that works). The workstation-rsync path
(2.5) is fine — the **installer's** sshd accepts root/no-password.

### B4 — `services.zfs.autoSnapshot` silently takes zero snapshots on TrueNAS datasets

Pinned module (`nixos/modules/tasks/filesystems/zfs.nix` @3c1b4ae, line 1038):
`ExecStart = zfs-auto-snapshot <flags> <label> <keep>` with **no dataset
argument** — the tool then only snapshots datasets with
`com.sun:auto-snapshot=true`, which TrueNAS datasets don't have (TrueNAS uses
its own snapshot system). The plan's "matches TrueNAS's 1-week lifetime"
produces nothing; the protection gap is invisible until you need a snapshot.

Fix: `zfs set com.sun:auto-snapshot=true main` (inheritable, pool-wide — same
coverage as the TrueNAS task) at 2.8/2.9, or a oneshot in zfs.nix.

Corollary: enabling autoSnapshot creates **all five** timers (frequent 15-min
×4, hourly ×24, weekly ×4, monthly ×12 — module defaults), not just daily.
Either set the unwanted counters explicitly or expect the extra snapshots.
(Same module section: `zfs-scrub` with `pools = [ "main" ]` runs
`zpool scrub -w main` on the **VM** during Phase 1 → weekly failed unit;
harmless but contradicts 1.3's "no failed units" if the timer fires.)

### B5 — the plan's own kernel fact contradicts the flake

`generic/min.nix:11` sets `boot.kernelPackages = pkgs.linuxPackages_latest` for
all hosts; melon's kernel evaluates to **7.3.7**. Pinned
`pkgs/os-specific/linux/zfs/2_4.nix` has
`kernelMaxSupportedMajorMinor = "7.2"` — zfs 2.4.4 is marked broken against
7.3.7, so 1.1 as written fails at the 1.2 build gate. The plan's
verified-facts table even says "don't use linuxPackages_latest" — it just never
applied its own finding to the flake.

Fix in 1.1: zfs.nix must also switch `boot.kernelPackages` (e.g.
`lib.mkDefault pkgs.linuxPackages`, the 6.18 line the plan names). Note this
downgrades the VM's kernel at 1.3 — fine, but worth saying.

### B6 — 2.10's repo copy is impossible: `/tmp/repo` dies at first boot

The 2.5 rsync lands in the **installer's** tmpfs; after the 2.7 reboot it's
gone. "Copy the repo for future switches: `/tmp/repo → /home/daniel/repos/nixos`"
(2.10) has no source.

Fix: at the end of 2.6, while still on the installer:
`mkdir -p /mnt/home/daniel && cp -a /tmp/repo /mnt/home/daniel/repos/nixos` —
or re-rsync from the workstation at 2.10 after `systemctl start sshd` (see B3).

### B7 — daily auto-upgrade from GitHub silently reverts both Phase 1 and the 2.11 edit

`generic/autoUpgrade.nix:3-7`:
`system.autoUpgrade = { enable = true; flake = "github:Daniel-W-Innes/nixos"; dates = "18:00"; randomizedDelaySec = "45min"; }`
— melon rebuilds itself from the **GitHub mirror every day at ~18:00**. Three
consequences the plan misses:

1. **Phase 1**: if the 1.1 commit isn't pushed to GitHub master, the VM
   auto-reverts to the non-zfs config at 18:00, undoing 1.3.
2. **Global-rule violation risk**: the mid-cutover note says push to GitHub
   before 2.2 — but if the cutover commit (CIFS removed) reaches GitHub master
   while the VM is still running, the VM's 18:00 auto-upgrade switches it to
   the cutover config. "Never switch the VM to the cutover config" is enforced
   only if the push happens **after 2.1**, or autoUpgrade is disabled on the
   VM for Phase 1.
3. **Post-cutover**: 2.11's uncommented `extraPools` lives only in melon's
   working tree; the first 18:00 auto-upgrade switches melon to GitHub's
   config (extraPools commented) → next reboot imports no pool →
   transmission/immich/bookorbit down. The uncomment **must** be committed and
   pushed to forgejo *and* the GitHub mirror before 18:00 on cutover day (the
   mirror isn't a git remote — it's synced manually, and `autoUpgrade` makes
   it load-bearing). Add this as an explicit step and a 2.12 check ("local
   config == GitHub master").

### B8 — 2.5 must replace two files, not one

The plan only names facter.json, but `hosts/melon/configuration.nix:4-6`
imports `./hardware-configuration.nix`, which pins the entire VM world:
`qemu-guest.nix` profile (line 8), `virtio_pci`/`virtio_blk` initrd modules
(15, 17), `kvm-intel` (20), the old LUKS mapper + by-uuid (24, 28-29), the old
ESP (32). facter.json contains no filesystem/LUKS/partition data at all
(hardware inventory only), so it can't compensate. The generated
`hardware-configuration.nix` must **replace**
`hosts/melon/hardware-configuration.nix` inside `/tmp/repo` — and be edited to
**strip the swapDevices entries** the generator will pick up from the TrueNAS
disks' swap partitions (SCALE puts one on every data disk), which would
otherwise fight the 64 GiB swapfile (`configuration.nix:21-26`).

### B9 — rollback runbook step 3 can't work as written

`zfs inherit mountpoint` changes the property but does **not** remount;
`zfs mount -a` skips already-mounted datasets. The three datasets stay mounted
at `/mnt/media` etc., so the subsequent
`mkdir -p /mnt/main/Storage/Apps/Arr/media` + `mv` run against paths that don't
exist.

Fix: after `zfs inherit`, `zfs unmount` each of the three datasets, then
`zfs mount -a`.

---

## High

### H1 — the ownership model silently regresses for *new* files; the plan's checks won't see it

CIFS forced everything to `uid=media,gid=media 0660/0770`; local ZFS has real
umasks. The upstream transmission module (pinned rev) runs with
`UMask = 0066` → new downloads are `0600`/dirs `0711` owned
`transmission(70):media` — navidrome, jellyfin, and the arr stack
(supplementary group 987) can read the chmod'ed **existing** tree but not new
downloads; and files the arr apps create carry their own primary group, so
cross-app renames/imports can fail. 2.9's verify and 2.12's "transmission
lists torrents / navidrome scans" read existing files — the breakage first
appears on the next download.

Fixes: override `systemd.services.transmission.serviceConfig.UMask = "0002"`
in arr.nix, and add setgid (`chmod g+s`) or POSIX default ACLs on the shared
dirs (acltype=posix makes this work). Also: immich's upstream tmpfiles `e`
rule resets `/mnt/immich` to `0700 immich:media` on every switch — harmless
(sole consumer) but it overrides the plan's 770. And note
`services.transmission.group = "media"` (`arr.nix:348`) is load-bearing:
without it transmission runs 70:70 and loses access entirely.

### H2 — no time budget

2.8's scrub gates everything on a clean scrub of 4×16.4T raidz1 at 78%
(~36 TiB) — realistically 8–24 h. Then `chown -R` over the same volume
(hours), then the `/var` rsync — which includes the Prometheus TSDB
(`--storage.tsdb.retention.size=5TB`, Loki, influxdb — up to hundreds of GB)
plus, unless excluded, the stale 64 GiB swapfile: the 2.10 comment says "skip
/var/lib/swapfile" but **the rsync command has no `--exclude`** (confirmed:
swap is 64 GiB, `configuration.nix:21-26`). Add `--exclude=/var/lib/swapfile`
and a duration estimate per step.

### H3 — passphrase-unlock at every boot, console-only, forever

The VM's LUKS is passphrase-interactive (`hardware-configuration.nix:28-29`,
no keyfile), and post-migration the only console is iDRAC: every kernel-update
reboot, power event, or future maintenance needs someone at the iDRAC console.
The plan is silent on this. Consider `boot.initrd.network.ssh` (remote unlock)
or accept the iDRAC dependency deliberately — user decision, but it should be
one.

### H4 — `calibre.nix` is dead code; "4 CIFS entries" and the calibre-server check are phantom

`generic/server/all.nix` does not import `./calibre.nix` (verified: nothing
imports it), so only **3** live CIFS entries exist (arr, immich, bookorbit —
the `/mnt/references` entry in calibre.nix is a dead duplicate), and
`services.calibre-server.enable = false` in melon's actual closure (traefik
target inherits enable, `traefik-targets.nix:51-53`, so no route either).
2.12's "calibre-server … read /mnt/references" checks a service that isn't
running. Either the user wants calibre-server (then re-importing the module is
a separate enablement) or the plan should drop those references and the file.

### H5 — 2.5's command-hosts are unlabeled and the host private key never crosses to the installer

rsync runs on the workstation; `nixos-generate-config`, facter, and the
`install -m 0600 melon-bare /mnt/etc/ssh/…` run on the installer — but
`melon-bare` exists only on the workstation and the plan never says how it
gets there. Add `scp melon-bare melon-bare.pub root@10.8.8.140:` (or pipe
through ssh) and tag each 2.5 command with its host.

### H6 — UEFI boot mode was never recon'd

The plan partitions GPT/ESP and relies on systemd-boot +
`canTouchEfiVariables` — correct only if the T430 boots UEFI. Nothing in
Phase 0 records the boot mode (a one-line check of the TrueNAS boot drive's
partition table would settle it). Verify at 2.3 before partitioning; if the
box is legacy BIOS the whole 2.4 layout changes.

---

## Medium

- **M1 — 2.9's `mv … {configs,logs,server,temp} … || true` partially moves on
  any missing name** (brace-expansion mv aborts mid-way; the `|| true` swallows
  it). Rollback-tolerant since nothing is deleted, but prefer per-dir
  `[ -d x ] && mv`. Same for the Calibre line. Also
  `mv /mnt/media/media/* … && rmdir` fails if `media/` holds a dotfile — recon
  never listed Arr-root/`media/` contents; add `ls -la` to the 2.9 pre-check.
- **M2 — `.stfolder` move**: no syncthing in the repo (verified), so the flake
  doesn't care — but `.stfolder`'s presence means a syncthing daemon outside
  the repo (workstation/cucamelon, unmanaged) may be syncing ReferencesV2.
  Moving `.stfolder` breaks that folder's identity; check for stray syncthing
  clients before 2.9.
- **M3 — 2.9's verify "`sudo -u <service-uid>`" is invalid syntax and
  mistimed.** `sudo -u` takes a name; and immich's uid is **979 only after the
  /var lift** — dynamic uids live in `/var/lib/nixos/uid-map`, which 2.10
  rsyncs over the fresh system's map (that's exactly why the 979 chown is
  safe — worth a comment in the plan: uid-map preservation is load-bearing).
  At 2.9 the new system's immich may not exist yet. Use
  `setpriv --reuid=979 --regid=987 --clear-groups ls /mnt/immich` etc.
- **M4 — `generic/prometheus.nix:16,22` hardcodes `-i enp8s0`** (onion's NIC
  name) for the node/process-exporter firewall filters — it never matched
  melon's `ens3` and won't match the bare-metal NIC either. Pre-existing, but
  2.12's "node+process exporters up" should be checked with this in mind;
  clean up to the real NIC name post-cutover.
- **M5 — 1.5/3.6 enumeration gaps**: 1.5 should name the secrets being retired
  (`copyparty-metrics.age` + `secrets/secrets.nix:29-32`,
  `pumpkin-smb-credentials.age` + `:49-52`) and the exact removals (smokeping =
  only the pumpkin target at `visibility.nix:1140`; iperf = only the pumpkin
  entry in the `iperf-probe.nix:26` loop; stale
  `/run/iperf-probe/iperf3-pumpkin…prom` self-heals at the cutover reboot).
  3.6's doc list is incomplete: `CLAUDE.md:17`, `docs/debug.md:11`,
  `docs/debug/transmission.md:12-13`, `docs/debug/known-noise.md:16`,
  `docs/debug/planned-fixes.md:10`, `docs/debug/lidarr.md:9`,
  `docs/debug/worked-example.md:9`, stale comments `arr.nix:256,268`. Also:
  **`docs/persistence-plan.md` does not exist on this branch** — it lives only
  on `preservation-plan`; 3.6's "mark it superseded" needs the file checked
  out first or dropped.
- **M6 — `media` 990/987 lives inside `smb.nix:12-19`**, the same module being
  gutted by 1.5. The plan says keep them — just be precise that the
  users/groups block stays in place (daniel's `media` membership at
  `min.nix:75` and ~15 services depend on it).
- **M7 — smartd details**: the plan says "SHORT daily + LONG first-Sunday" —
  express as explicit `smartd.conf` `-s` directives; also verify smartd
  behaves on the VM at 1.3 (virtio disks — with DEVICESCAN it should stay
  green, but check).
- **M8 — GATE 0 passed while 0.6 is unchecked** (line 115-116 vs 121-122,
  which also says "0.6 done"). Doc hygiene.
- **M9 — Phase 3 suggestion**: `zfs mount -a` at every NixOS boot will also
  mount the decommissioned TrueNAS datasets (`main/.system`, `ix-applications`,
  `ix-apps`, `.ix-virt`, stopped-HAOS…). Setting `canmount=off` on those in
  Phase 3 keeps them on disk (no deletion) but out of every boot.
- **M10 — 2.12 checklist wording**: "calibre-server" (H4), and consider adding
  a *write* test (download a torrent → navidrome/jellyfin sees it) so H1 can't
  slip through.

---

## Verified correct (so the good parts get credit)

- Flake inputs are all GitHub-hosted — `nixos-install` at 2.6 works with
  forgejo down. nixpkgs rev in flake.lock **is** the plan's cited `3c1b4ae`.
- Melon has no static IP/interface config — NetworkManager+DHCP
  (`min.nix:46-50`), so the 2.3 DHCP-reservation flow works exactly as
  planned, and `10.8.8.140` appears nowhere in config (only the audiomuse
  cert SAN, which is unchanged post-cutover).
- No unit hard-depends on the CIFS mount units (no `Requires=`/`After=` on
  `mnt-*.mount`; automount-on-demand coupling only) — removing the entries
  can't hard-fail a service.
- All live consumers of the three paths are in gid 987 (`transmission
  group = media` arr.nix:348, navidrome :377, immich `group = media`
  immich.nix:24, bookorbit PUID=990/PGID=987 modules/bookorbit.nix:137-138) —
  the 2.9 chown/chmod works for the existing tree.
- Traefik state (`acme.json`, log) is in `/var/lib/traefik` — covered by the
  2.10 /var rsync; traefik reads nothing under /mnt.
- `zfs-import-main` is idempotent (script checks `poolImported` first) — no
  transient failure at the 2.11 switch.
- No NFS leftovers; the plan's pumpkin removal targets are the right ones
  (scrape job, smokeping host entry, iperf target); unpoller/radish untouched;
  uptime-kuma monitors correctly identified as DB-side (3.7).
