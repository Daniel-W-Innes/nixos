Adversarial review: Melon bare-metal migration

Not ready to execute Review based on supplied plan

Verdict: The architecture is sound, but I would not authorize Phase 2 yet. There are several potentially destructive or recovery-compromising gaps, particularly around pool import, rollback, filesystem ownership, initrd SSH, and the first-boot sequence.

The most important distinction: a migration can succeed technically while silently compromising the ability to roll back. This plan needs to prove both outcomes independently.

I am treating the following as adversarial assumptions:

- Commands may fail halfway through.
- A reboot may happen at the worst possible moment.
- A command may affect a different disk or dataset than intended.
- A successful read test does not prove a successful write path.
- A rollback procedure must work from the actual intermediate state, not just the intended final state.
- A person executing the plan may have only the iDRAC console available.

I would classify findings as:

- CRITICAL — potentially irreversible data loss, loss of rollback, or an unbootable system.
- HIGH — likely outage, corrupted migration state, or incomplete recovery.
- MEDIUM — operational weakness or unhandled edge case.
- LOW — documentation or maintainability issue.

1. Critical and high-priority findings

C1. The rollback procedure does not establish that the original dataset contents can be restored

CRITICAL Phase 2.9 / Rollback

The plan changes three datasets in place:

- main/Storage/Apps/Arr
- main/Storage/Apps/Calibre
- main/Storage/Apps/Immich/data

It also changes ACL properties, ownership, permissions, mountpoints, and directory layout.

The rollback procedure reverses mountpoints and directory shuffles, but it does not reverse the ACL changes, recursive chown, or recursive chmod.

That matters because the TrueNAS VM previously accessed these datasets through SMB/CIFS with forced UID mapping. After migration, the data has actual POSIX ownership and permissions.

The statement that the chown pass is harmless to the VM is not sufficient.

Required correction:

- Record the original ACL properties and their inheritance sources for every affected dataset.
- Record original ownership and mode information, including ACLs, before changing anything.
- Test actual TrueNAS SMB access after rollback on a representative clone or test dataset.
- Explicitly define whether rollback restores original ACL semantics or merely restores service availability.

The snapshots taken before the ACL changes are useful, but the rollback procedure never actually uses them.

A snapshot is not a rollback plan until its restoration procedure and consequences have been documented.

C2. The rollback runbook assumes the original directory structure without proving it

CRITICAL Phase 2.9 / Rollback

The forward migration uses:

bash

mv /mnt/media/media/* /mnt/media/

and:

bash

mv /mnt/references/ReferencesV2/* /mnt/references/

These are not complete directory moves. Shell globbing excludes hidden files.

The plan recognizes this and checks for dotfiles, but it does not provide an explicit inventory-and-preservation procedure for them.

There are additional concerns:

- The rollback's hardcoded Arr directory list may not match the actual contents moved.
- The rollback does not prove that all moved items are represented in that list.
- The Calibre rollback moves everything except config, which assumes the dataset layout is exactly as expected.
- The rollback's .truenas-app recovery can encounter filename collisions.

Required correction:

Use a manifest-based migration.

Before moving anything, generate a complete inventory including hidden entries, file types, ownership, and relative paths. Record the exact set of entries moved. Verify that the destination contains the same entries before proceeding.

The rollback should consume that manifest rather than a hand-maintained list.

Do not treat an empty-looking directory as proof that its contents were completely migrated.

C3. The initrd SSH unlock configuration is insufficiently specified

CRITICAL Phase 1.5 / 2.4 / 2.11

The plan specifies:

nix

boot.initrd.network.enable = true;
boot.initrd.network.ssh = {
  enable = true;
  authorizedKeys = [ ... ];
};

But this is not a complete operational specification for remote unlocking.

The plan must establish:

- Which initrd SSH host key is used.
- How that key is provisioned and persisted.
- Whether the initrd has the required network driver and firmware.
- Whether DHCP or static addressing is configured.
- Whether the initrd SSH service is reachable through the actual firewall and network path.
- How the operator verifies the host identity before entering the LUKS passphrase.
- How recovery works if the network fails before the encrypted root is unlocked.

The fact that the normal system has SSH access does not establish that the initrd does.

There is also a distinction between the regular system's SSH host key and the initrd SSH host key. The plan pre-seeds the regular host key for agenix, but does not explicitly document the initrd host-key lifecycle.

Required correction: Make successful remote unlocking an installation acceptance test, not merely something inferred from configuration.

Also document the physical-console fallback. iDRAC must remain a viable recovery path even if the initrd network is unavailable.

C4. The ZFS ACL conversion is more dangerous than the plan acknowledges

CRITICAL Phase 2.9

This deserves its own finding, separate from rollback.

The plan assumes:

bash

zfs set acltype=posix aclmode=discard aclinherit=discard DATASET

followed by recursive ownership and permission changes will produce a predictable POSIX permission model.

That assumption needs stronger validation.

TrueNAS documentation explicitly warns that changing from NFSv4 ACLs to POSIX ACLs does not simply convert existing native ACLs into POSIX extended attributes. Existing native ACL information can continue to influence access checks. TrueNAS also warns that ACL changes and recursive permission changes can be destructive.

TrueNAS Documentation Hub

+1

Required correction:

For each dataset:

1. Record the original ACL type and properties.
2. Establish whether existing files have non-trivial ACLs.
3. Test the proposed conversion on a clone containing representative files and directories.
4. Test access as every relevant service UID/GID.
5. Test both existing files and newly created files.
6. Test the original TrueNAS SMB access model after rollback.

The existing clone test is a good start, but testing only a few chown/chmod operations is not enough.

C5. The rollback commands contain a command-line error

CRITICAL Rollback step 3

The runbook says:

bash

zfs unmount main/Storage/Apps/Arr main/Storage/Apps/Calibre main/Storage/Apps/Immich/data

OpenZFS documents zfs unmount as accepting -a or one filesystem/mountpoint, not an arbitrary list of filesystem arguments.

OpenZFS documentation

+1

Consequently, the rollback command as written is not reliable.

Required correction: Use three individually checked unmount operations, or a carefully scoped unmount-all operation after verifying what else is mounted.

Also verify that the datasets are actually unmounted before running zfs mount -a.

Do not assume the first failed command leaves the system in the expected state.

H1. Initrd SSH host keys are missing entirely

HIGH Phase 1.5

This is a concrete configuration omission, not just a documentation concern.

The NixOS initrd SSH module has a hostKeys option. Its default is an empty list, and ignoreEmptyHostKeys defaults to false.

GitHub

Your configuration enables initrd SSH but never specifies:

nix

boot.initrd.network.ssh.hostKeys

This is likely to cause a configuration assertion failure.

More importantly, NixOS explicitly warns against reusing ordinary SSH host private keys for initrd SSH. They can be exposed through the unencrypted boot environment or Nix store.

GitHub

Required correction:

- Generate a separate initrd SSH host key.
- Specify it through hostKeys.
- Establish where the private key lives and how it survives rebuilds.
- Verify its exposure characteristics for the actual bootloader.
- Verify the workstation's known_hosts handling.

Do not reuse melon-bare.

This should become a mandatory build gate in Phase 1.5.

H2. The disk-identification safeguard is not strong enough

HIGH Phase 2.3–2.4

The plan correctly insists on serial-based identification. However, it then gives destructive commands using a placeholder:

bash

parted -s /dev/disk/by-id/<newdrive> mklabel gpt

The procedure doesn't explicitly require a second independent confirmation immediately before partitioning.

There is also a distinction between identifying the physical disk and identifying its partitions.

Required correction:

Before any destructive command, verify:

- Physical disk serial.
- Model and capacity.
- Existing partition table.
- Parent disk associated with every partition path.
- No pool member serial matches the target.
- The selected device is the newly installed drive.

Save the confirmation output in the migration scratch directory.

I would make this a hard stop if any identifier is ambiguous.

Also, do not rely exclusively on the installer-generated /dev/sdX names.

H3. The plan has an unresolved bootloader rollback dependency

HIGH Phase 2.3–2.7

The plan detects UEFI versus legacy BIOS:

bash

ls /sys/firmware/efi

But I3 still lists the TrueNAS boot-drive type as an unresolved input.

These are two different questions:

1. What firmware mode is the T430 currently booted in?
2. What boot mode and configuration does the original TrueNAS boot installation require?

The installer being booted in UEFI mode does not prove that the TrueNAS installation will remain bootable under the same firmware settings after installation.

Required correction:

Before Phase 2:

- Record the existing BIOS/UEFI configuration.
- Record the TrueNAS bootloader type.
- Record boot order and relevant firmware settings.
- Verify that adding the new ESP does not change the old drive's bootability.
- Test selecting the original TrueNAS drive in the boot menu.

This is particularly important because the entire rollback strategy depends on the original TrueNAS installation remaining intact and bootable.

H4. The pool import procedure needs an explicit ownership check

HIGH Phase 2.8

The plan says:

bash

zpool import
zpool import -f -N main

The first command lists importable pools; it does not import one.

The second command performs the actual import.

That distinction is fine, but the procedure needs an explicit check that:

- The expected pool GUID is being imported.
- All four expected member disks are present.
- The pool is not already imported.
- The pool is not degraded.
- No unexpected pool is being selected.
- The pool's hostid and import status are understood.

The pool name main is not a sufficient identity check.

Required correction: Record the pool GUID in Phase 0 and require it to match before import.

Also, make -f a conditional recovery action rather than an ordinary fallback. If the normal import fails, investigate the reason before forcing it.

The fact that the old host has been shut down does not automatically establish why an import failed.

H5. The migration has no independent backup of the most important state

HIGH Phase 0 / Phase 2

The TrueNAS configuration backup is useful, but it is not a backup of the actual data.

The plan's rollback is primarily:

- Reboot TrueNAS.
- Re-import the original pool.
- Restore original mountpoints and directory layout.
- Restart the VM.

That works only if the pool remains healthy and the in-place modifications can be reversed.

There is no independent copy of the three modified datasets.

The snapshots protect against some mistakes, but they are stored on the same pool and are not independent backups.

Required correction:

At minimum, explicitly accept this risk as a migration decision.

For the highest-value datasets, consider an independent backup or replication before beginning. If that is impractical, establish a verified snapshot-retention and recovery procedure, and document that pool failure during migration is outside the rollback guarantee.

The existing no-deletion policy is good, but preservation is not the same thing as independent recoverability.

2. Additional high-priority operational findings

H6. The disk health acceptance criteria are too weak

HIGH I3 / Phase 1.6

The selected ST2000NM0033 has:

- 19,458 power-on hours.
- A passed SMART assessment.
- Zero reallocated, pending, and uncorrectable sectors.
- Zero CRC errors.
- No completed long self-test.

A successful SMART short test is not equivalent to a completed extended test.

This is particularly relevant because this disk becomes the sole OS disk. The old TrueNAS boot drive is retained as rollback, but the new NixOS installation itself has no redundant boot device.

Required correction: Complete and record an extended SMART test before installation, if the drive remains available for testing. Record its serial and final SMART attributes.

I would not make this a reason to abandon the chosen drive, but I would not call its health fully qualified yet.

H7. The migration's data-integrity gate is too late

HIGH Phase 2.8–2.12

The plan allows the following to happen before the pool scrub completes:

- Dataset property modifications.
- ACL changes.
- Directory moves.
- Ownership changes.
- A multi-terabyte VM-state migration.

The baseline snapshot is good protection against logical mistakes. However, the scrub is the first full-pool integrity check after import.

If it discovers damage, you may already have modified substantial amounts of metadata and permissions.

Required correction:

I would change the ordering:

1. Import read-only initially if practical.
2. Verify pool GUID, topology, and health.
3. Complete the scrub.
4. Review the scrub result.
5. Only then begin dataset modifications.

This adds time but creates a much cleaner decision boundary.

At minimum, do not make the current GATE 2 the first point where the scrub result is reviewed.

H8. The chown/chmod pass may break consumers beyond the ones explicitly tested

HIGH Phase 2.9 / 2.12

The plan changes all files under three datasets:

bash

chown -R 990:987 ...
chmod -R u+rwX,g+rwX,o-rwx ...

This is a broad permissions transformation.

The plan tests selected UIDs, but the actual consumers include multiple applications and service accounts.

Potential problems include:

- A consumer that does not belong to group 987.
- A service that expects world-readable media.
- Files with intentionally distinct ownership.
- Existing executable or special permission bits.
- Application-specific permissions on configuration and metadata directories.
- ACLs that continue to influence access after the property changes.

Required correction:

Build a consumer-to-UID/GID/access matrix.

Include every service accessing:

- /mnt/media
- /mnt/references
- /mnt/immich

Test actual application operations, not just directory listings.

In particular, verify bookorbit's real service identity and its access to Calibre's metadata, not simply a test under UID 990.

H9. The VM state migration lacks a quantified completeness check

HIGH Phase 2.10

The current verification is:

bash

du -s source target

That is insufficient for a migration involving /var, particularly when excluding the swapfile.

Equal or approximately equal disk usage does not establish that the right files arrived.

It can conceal:

- Missing files.
- Incorrect ownership.
- Missing extended attributes.
- Missing hardlinks.
- Files copied into the wrong location.
- Unexpected files already present in the destination.

Required correction:

Record source and destination manifests.

At minimum, compare:

- Relative paths.
- File types.
- Numeric ownership.
- Modes.
- Symlink targets.
- File sizes.
- Extended attributes on representative files.
- Hashes for critical application state.

Pay particular attention to:

- /var/lib/forgejo
- Prometheus TSDB
- Loki
- InfluxDB
- /var/lib/nixos/uid-map
- Uptime Kuma's state database.

The uptime-kuma database is especially important because the plan relies on it surviving the migration.

H10. There is no explicit free-space gate for the new root filesystem

HIGH Phase 2.4 / 2.10

The new OS drive is 2 TB.

The plan copies /var, /home, /root, and selected /mnt content onto it.

The /var directory alone contains substantial monitoring history, and the VM's old root filesystem capacity and actual consumption are not recorded in the plan.

A 2 TB drive being larger than the VM's nominal root disk is not enough.

Required correction:

Before installation, record:

bash

df -h /
du -xsh /var /home /root /mnt
du -xsh /var/lib/prometheus /var/lib/loki /var/lib/influxdb

Adjust the last three paths to their actual locations.

Then calculate the required target capacity, including:

- Existing data.
- Filesystem overhead.
- Nix store growth.
- Swapfile allocation.
- Operational headroom.
- Future monitoring retention.

Do not start the VM lift without an explicit capacity acceptance.

H11. The network recovery path is not tested independently of normal boot

HIGH Phase 2.3 / 2.7 / 2.11

The plan depends on:

- DHCP reservation on radish.
- The new NIC MAC.
- 10.8.8.140.
- Initrd SSH for unlocking.
- Normal SSH after activation.

There are multiple independent failure points here.

For example, the initrd can successfully unlock LUKS but the normal OS can subsequently fail to obtain its expected address.

Or the normal OS can work while initrd SSH fails because the initrd does not have the correct NIC driver.

Required correction:

Test both network stages independently:

1. Initrd network acquisition and SSH reachability.
2. Normal-system network acquisition and SSH reachability.

Document the iDRAC recovery path if either fails.

Do not make the first successful initrd SSH unlock the only evidence that the system is recoverable.

H12. The rollback retention period is not a defined operational commitment

HIGH I8 / Phase 3

The plan suggests two weeks but leaves I8 open.

The rollback strategy depends on retaining:

- The original TrueNAS boot disk.
- The original Melon VM zvol.
- The original VM configuration.
- The old host key in agenix.
- The original dataset contents and recoverable layout.

These need to remain available for the entire rollback window.

The problem is that Phase 3.3 retires the old host key, while 3.5 removes the TrueNAS boot drive. Both are effectively closure actions.

Required correction:

Set I8 before GATE 0.

Define the retention clock's starting event explicitly. My recommendation would be the date of GATE 2.12 sign-off, not the date of the first successful boot.

Also define whether any serious post-migration incident resets the retention clock.

3. Medium-priority findings and execution traps

M1. The ACL clone test is not actually executable as written

MEDIUM Phase 2.9

The plan creates:

bash

zfs clone main/Storage/Apps/Arr@pre-acl-change main/acl-test

But it never assigns the clone a unique mountpoint or explicitly mounts it.

The clone should not be assumed to be mounted at a usable, independent location.

Correction: Assign a dedicated test mountpoint, verify that it is not occupied, explicitly mount the clone, perform the test, unmount it, and destroy it.

Also, only Arr is cloned. Calibre and Immich have snapshots but are not independently tested for the ACL transformation.

Test all three.

M2. Hidden-file handling is still an execution hazard

MEDIUM Phase 2.9

Both moves use shell globs:

bash

mv /mnt/media/media/* /mnt/media/
mv /mnt/references/ReferencesV2/* /mnt/references/

Neither includes hidden entries.

The plan's pre-check is helpful, but it doesn't provide a complete procedure for handling unexpected hidden files.

Correction: Explicitly inventory hidden entries and either move them or document why they must remain. Require an empty source directory before proceeding.

Do not continue just because the visible files have moved.

M3. The plan has a missing phase reference

MEDIUM I3

I3 says:

TrueNAS boot drive type (for BIOS rollback path). Needed at Phase 1.7.

There is no Phase 1.7.

This is an unresolved input with no corresponding execution step.

Add an explicit Phase 1.7 before physical installation, covering existing boot mode and firmware rollback verification.

M4. The snapshot policy has an unclear ownership transition

MEDIUM Phase 0 / Phase 1.5 / Phase 2.8

The original TrueNAS snapshot task is pool-wide, daily, one-week retention.

The replacement is NixOS autoSnapshot.

These are not necessarily equivalent policies in terms of:

- Snapshot naming.
- Retention behavior.
- Dataset coverage.
- Excluded datasets.
- Failure reporting.
- Scheduling semantics.

The plan correctly identifies the need for com.sun:auto-snapshot=true, but needs an actual comparison of the resulting snapshot schedule against the original.

Correction: Define the expected snapshot inventory after one day and after one week, then verify it after cutover.

Also verify whether any datasets should intentionally be excluded.

M5. The migration has no explicit service-start ordering proof

MEDIUM Phase 2.7–2.11

Booting rescue is a good idea, but the plan assumes that switching from rescue to the normal configuration will produce the intended mount/service ordering.

The critical dependencies are:

- ZFS pool import.
- Dataset mounting.
- Immich's mount.
- Media and references mounts.
- Application startup.
- Transmission and its download paths.
- Monitoring services.

Correction: Inspect the actual generated systemd dependencies for the relevant mount units and services.

A clean systemctl --failed is not proof that a service started against the correct filesystem.

Verify that applications cannot silently create empty directories on the OS root filesystem when their intended ZFS mount is absent.

M6. The new root filesystem's backup story is unspecified

MEDIUM Phase 3

The migration moves the OS off TrueNAS, but the new encrypted root disk becomes a single point of failure.

The plan preserves the old VM zvol and TrueNAS boot disk temporarily. Neither is a continuing backup of the new bare-metal system.

The future Borg migration is explicitly out of scope, which is reasonable, but there should be an interim recovery strategy.

At minimum, document:

- How the NixOS root is rebuilt.
- Where its persistent application state is backed up.
- How the LUKS recovery process works if the boot disk fails.
- Whether the configuration and secrets can be recovered without the old VM.

M7. The installer workflow has a fragile dependency on the workstation

MEDIUM Phase 2.5–2.6

The workstation is simultaneously:

- The Git repository source.
- The virtual-media host.
- The SSH control machine.
- The source of the private host key.
- The source of the flake.

The plan recognizes this dependency, which is good.

However, it does not define what happens if the workstation reboots, loses connectivity, or its disk becomes unavailable during the installation.

Correction: Before Phase 2, create a verified offline copy of the repo, generated keys, and installer instructions on a second accessible device or storage location.

Keep the private key protected. Do not casually distribute it with the repository.

M8. The old VM's autostart state needs a stronger restoration procedure

MEDIUM Phase 2.1 / Rollback

You record the old autostart value and disable it.

The rollback instructions say to start the VM manually.

But there is no explicit instruction to restore the original autostart setting if the migration is abandoned.

Correction: Include restoration of the original VM configuration as a rollback step, including autostart.

M9. The 2.9 directory reshuffle needs interruption recovery

MEDIUM Phase 2.9

The moves are individually fast, but the overall operation consists of multiple separate commands.

An interruption between them can leave:

- Some media files at the new root.
- Some files in the original subdirectory.
- Some application directories moved into .truenas-app.
- Some hidden entries unmoved.

There is no explicit checkpoint between each dataset.

Correction: Treat Arr, Calibre, and Immich as separate transactions.

For each one:

1. Capture the pre-state manifest.
2. Apply the property changes.
3. Perform the move.
4. Validate the destination.
5. Record completion.
6. Only then begin the next dataset.

Never infer completion from the last command in a pasted shell block.

M10. The final decommissioning step is broader than necessary

MEDIUM Phase 3.8

The plan proposes:

bash

zfs set canmount=off main/.system main/ix-applications main/ix-apps main/.ix-virt ...

This is a reasonable way to stop obsolete datasets from mounting, but the target list must be exact.

In particular:

- .system is a TrueNAS-managed dataset.
- ix-applications and ix-apps represent different application-storage generations.
- .ix-virt belongs to the virtualization subsystem.
- Stopped VMs and application datasets may have nested datasets.

Correction: Generate and review the complete recursive dataset inventory first. Record each target's original canmount value.

Do not apply a broad command based on names alone. Preserve the ability to reverse every individual change.

4. Things the plan gets right

An adversarial review should also distinguish genuine strengths from problems.

These decisions are sound:

1. Preserving the original TrueNAS boot disk. This is the strongest rollback mechanism in the plan.
2. Keeping the Melon VM zvol. The original VM remains a meaningful recovery option.
3. Using the existing pool hostid. Avoids unnecessary forced imports.
4. Never running zpool upgrade. Essential to preserving compatibility with the original TrueNAS environment.
5. Using an additional OS disk. Avoids repurposing a pool member.
6. Separating Phase 1a from Phase 1b. Proving the ZFS stack on the VM before preparing the bare-metal configuration is sensible.
7. Never deploying the cutover configuration to the VM. This avoids accidentally destroying the known-good CIFS-based configuration.
8. Pre-seeding the agenix identity. Correctly addresses the first-activation dependency.
9. Using rsync -aHAX --numeric-ids. Appropriate for preserving important Linux filesystem metadata.
10. Retaining all TrueNAS data. Particularly sensible given the planned future Borg transition.
11. Using rescue mode. Prevents normal services from racing filesystem migration.
12. Explicit write-path testing. The torrent test is much stronger than merely checking directory permissions.
13. Keeping radish and unpoller. Correctly separates the router hardware from the decommissioned TrueNAS services.

I would preserve these architectural decisions.

5. Required changes before authorization

Here is the remediation list I would actually put into the plan.

Remediation tracker

0/21

[ ]C1Document original ACL/ownership recovery and test SMB rollback.

[ ]C2Create complete directory manifests and manifest-driven rollback.

[ ]C3/H1Configure separate initrd SSH host keys and test remote unlocking.

[ ]C4Prove ACL conversion on representative clones of all three datasets.

[ ]C5Correct the rollback unmount commands.

[ ]H2Add immediate pre-partition serial and pool-member verification.

[ ]H3/M3Resolve the missing Phase 1.7 and verify firmware rollback.

[ ]H4Record and verify the pool GUID before import.

[ ]H5Explicitly accept or mitigate the lack of independent data backup.

[ ]H6Complete the new disk's extended SMART test.

[ ]H7Move the clean scrub acceptance gate ahead of dataset modifications.

[ ]H8Create a complete service UID/GID/access matrix.

[ ]H9Add source/destination migration manifests and critical-file checks.

[ ]H10Measure actual data consumption and prove root filesystem headroom.

[ ]H11Test initrd and normal network recovery independently.

[ ]H12Set the rollback retention period before GATE 0.

[ ]M1Make the ACL clone test independently mountable.

[ ]M2/M9Make each directory move a separately verified transaction.

[ ]M4/M5Verify snapshot equivalence and mount/service dependencies.

[ ]M6/M7/M8Document interim recovery, workstation failure, and VM restoration.

[ ]M10Inventory and individually approve Phase 3.8 targets.

6. Revised execution gates

I would strengthen the gates as follows.

Gate | Required evidence
GATE 0 | Complete inventory, pool GUID, original ACL/ownership records, boot configuration, retention decision and backup-risk acceptance.
GATE 1 | Both configurations build; initrd host key configured; VM deployment proven; cutover configuration never deployed to VM.
GATE 2A | TrueNAS shutdown, new disk independently identified, firmware rollback verified, pool imported and clean scrub completed.
GATE 2B | All three datasets migrated, manifests verified, permissions tested, VM state copied and critical data checked.
GATE 2C | Normal boot, automatic pool import, initrd SSH unlock, all mounts and services verified.
GATE 2D | Full application write-path tests, monitoring, CI and external access confirmed.
GATE 3 | Retention elapsed, rollback assets explicitly released, and decommissioning inventory reviewed.

The important change is splitting GATE 2 into separate integrity and operational acceptance gates.

A clean boot should not authorize decommissioning.

7. Final assessment

NO-GO for Phase 2

GO for Phase 1 preparation, subject to the initrd SSH correction and build verification.

NO-GO for destructive dataset operations until ACL conversion, clone testing, rollback, and manifest requirements are resolved.

NO-GO for Phase 3 until the retention period and complete application acceptance criteria are satisfied.

My three biggest concerns, in order, are:

1. ACL conversion and rollback: You are changing the actual data and permissions in place. The existing rollback is not a complete reversal.
2. Initrd SSH: The configuration is missing a required host-key specification and lacks a complete key lifecycle.
3. Migration integrity: The current manifests, checksums, and capacity checks do not adequately establish that the new machine contains a complete and usable copy of the old machine's state.

One further architectural observation: this migration has an unusually good rollback foundation because the original TrueNAS installation and VM are retained. Don't weaken that advantage by allowing the rollback mechanism to depend on undocumented assumptions about the state of the modified pool.

My recommendation: Fix the critical findings first, then do a tabletop rehearsal of the rollback at three interruption points: immediately after pool import, halfway through the Arr directory migration, and after the VM state copy but before the first normal boot.

If all three recovery scenarios are executable from the documented runbook, the plan will be substantially more defensible.

Sources checked

I checked the relevant NixOS initrd SSH configuration and TrueNAS ACL documentation against the plan:

- NixOS initrd SSH module (https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/system/boot/initrd-ssh.nix?utm_source=chatgpt.com) — host keys, authorized keys and private-key exposure.
- TrueNAS 25.10 ACL configuration (https://cdn.truenas.com/docs/scale/25.10/scaletutorials/datasets/permissionsscale/?utm_source=chatgpt.com) — ACL conversion and destructive permission changes.
- TrueNAS ACL guidance (https://www.truenas.com/docs/scale/datasets/permissions/configuringacls/?utm_source=chatgpt.com) — POSIX versus NFSv4 ACL behavior.
- OpenZFS zfs-unmount manual (https://openzfs.github.io/openzfs-docs/man/master/8/zfs-unmount.8.html?utm_source=chatgpt.com) — valid unmount syntax.
- NixOS configuration options (https://nixos.org/manual/nixos/stable/options?utm_source=chatgpt.com) — ZFS pool import configuration.

Scope limitation: This is an adversarial review of the supplied plan, not a build or execution audit of the actual NixOS repository. I have identified concrete configuration and command problems, but have not independently verified every claimed upstream module behavior against the exact pinned nixpkgs commit.

The next useful step is a targeted review of the actual hosts/melon and generic/server Nix expressions against these findings before any physical cutover.