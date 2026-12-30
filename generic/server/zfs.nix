{
  pkgs,
  lib,
  ...
}:

{
  boot = {
    # Enables boot.zfs (derived flag) for the bare-metal pool import.
    supportedFilesystems = [ "zfs" ];
    # min.nix pins linuxPackages_latest (7.3.7) for all hosts with a plain
    # definition, and zfs 2.4.4 is marked broken above kernel 7.2 — mkForce is
    # the only priority that wins; mkDefault loses regardless of import order.
    kernelPackages = lib.mkForce pkgs.linuxPackages;
    zfs.extraPools = [
      # Boot-time pool import: a reboot without a prior `zpool import` drops
      # the pool (2026-12-30, issue 19 follow-up).
      "main"
    ];
  };
  # SCALE's hostid — the cutover pool import succeeds without -f.
  networking.hostId = "5cdd15a7";
  services = {
    smartd = {
      enable = true;
      # SHORT daily 00:00 + LONG first Sunday 03:00 as ONE alternation — a second
      # -s directive would silently drop the first, and day-of-month is %02d so it
      # must be 0[1-7], never [1-7].
      defaults.autodetected = "-a -o on -S on -s (S/../.././00|L/../0[1-7]/7/03)";
    };
    zfs = {
      autoScrub = {
        enable = true;
        interval = "weekly";
        pools = [ "main" ];
      };
      autoSnapshot = {
        enable = true;
        daily = 7;
        # The module creates all five timers regardless of these counts; 0 only
        # skips snapshot creation (cleanup still runs, prefix-scoped). Inert
        # until 2.8 sets com.sun:auto-snapshot=true on the pool.
        frequent = 0;
        hourly = 0;
        weekly = 0;
        monthly = 0;
      };
    };
  };
}
