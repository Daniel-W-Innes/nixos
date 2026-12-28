{
  lib,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
  ];

  boot = {
    initrd.systemd.enable = true;
    # initrd ssh unlock (plan 1.5, I10): from the very first boot the LUKS
    # passphrase prompt appears on the workstation's ssh instead of the iDRAC
    # console. The initrd fingerprint equals the system's (melon-bare).
    initrd.network = {
      enable = true;
      ssh = {
        enable = true;
        authorizedKeys = [
          # daniel@onion
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPOhOXM61fK+PiqPSD8eZ+cW0ACcl8IeBJO14odVsmVU"
        ];
        # Copied by the initrdSecrets script at bootloader-INSTALL time (the
        # script embeds this literal path) — so it must exist (0644) on every
        # machine that installs this config's bootloader: the installer (2.5)
        # and melon itself for every switch (2.5's /mnt/etc install).
        hostKeys = [ /etc/melon-bare ];
      };
    };
    loader = {
      systemd-boot = {
        enable = true;
        # Cutover tool (1.5): min.nix sets editor = false, so 2.7 needs the boot
        # menu's `e` to append systemd.unit=rescue.target. mkForce — min.nix's
        # plain definition evaluates later. Restore false at 3.9.
        editor = lib.mkForce true;
      };
      efi.canTouchEfiVariables = true;
    };
    kernelParams = [
      "zswap.enabled=1" # enables zswap
      "zswap.compressor=lz4" # compression algorithm
      "zswap.max_pool_percent=20" # maximum percentage of RAM that zswap is allowed to use
      "zswap.shrinker_enabled=1" # whether to shrink the pool proactively on high memory pressure
    ];
  };
  networking.hostName = "melon";

  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 64 * 1024; # 64 GiB
    }
  ];
  systemd.oomd.enable = true;
}
