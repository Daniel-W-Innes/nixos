{
  pkgs,
  lib,
  ...
}:

{
  boot = {
    # Enables boot.zfs (derived flag) for the bare-metal pool import.
    # mkAfter: smb.nix sets supportedFilesystems = [ "cifs" ] with a plain "=".
    supportedFilesystems = lib.mkAfter [ "zfs" ];
    # min.nix pins linuxPackages_latest (7.3.7) for all hosts with a plain
    # definition, and zfs 2.4.4 is marked broken above kernel 7.2 — mkForce is
    # the only priority that wins; mkDefault loses regardless of import order.
    kernelPackages = lib.mkForce pkgs.linuxPackages;
  };
  # SCALE's hostid — the cutover pool import succeeds without -f.
  networking.hostId = "5cdd15a7";
  services.smartd = {
    enable = true;
    # SHORT daily 00:00 + LONG first Sunday 03:00 as ONE alternation — a second
    # -s directive would silently drop the first, and day-of-month is %02d so it
    # must be 0[1-7], never [1-7].
    defaults.autodetected = "-a -o on -S on -s (S/../.././00|L/../0[1-7]/7/03)";
    # VM phase only: DEVICESCAN finds no virtio disks and smartd would exit 17,
    # failing the Type=notify unit. REMOVE in the 1.5 cutover commit.
    extraOptions = [
      "-q"
      "nodev0"
    ];
  };
}
