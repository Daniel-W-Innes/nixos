{ config, ... }:

{
  # nixos-26.11: immich-ml has no cached build and must be built locally; its
  # pillow-jxl-plugin dep then builds from source too, and that build's check
  # phase needs python3Packages.openexr, which itself cannot build (its
  # pyproject wants build>=1.6.1 / scikit-build-core>=1.1.1, 26.11 ships
  # 1.5.1 / 1.0.2 — broken upstream, no cache entry). openexr is test-only
  # here, so skip the checks to build the wheel without it.
  # Remove this overlay once nixpkgs ships python3Packages.build >= 1.6.1 and
  # scikit-build-core >= 1.1.1 (or openexr relaxes its pyproject minimums):
  # then openexr/pillow-jxl-plugin/immich-ml get Hydra cache entries again and
  # the doCheck=false workaround is unnecessary. Verify with
  # `nix build .#nixosConfigurations.melon.pkgs.python3Packages.openexr`
  # against the pinned nixpkgs.
  # Note: must override python3 itself, not python3Packages — immich-ml builds
  # with `python3.override { self = python; }`, which re-points its package set
  # at the original python's pkgs and bypasses a python3Packages attr swap.
  nixpkgs.overlays = [
    (_final: prev: {
      python3 = prev.python3.override {
        packageOverrides = _pyFinal: pyPrev: {
          pillow-jxl-plugin = pyPrev.pillow-jxl-plugin.overridePythonAttrs {
            doCheck = false;
          };
        };
      };
    })
  ];

  fileSystems."/mnt/immich" = {
    device = "//pumpkin.lc.brotherwolf.ca/Immich";
    fsType = "cifs";
    options = [
      "credentials=${config.age.secrets.pumpkin-smb-credentials.path}"
      "x-systemd.automount"
      "noauto"
      "nofail"
      "uid=immich"
      "gid=media"
      "file_mode=0660"
      "dir_mode=0770"
    ];
  };

  services.immich = {
    enable = true;
    group = "media";
    mediaLocation = "/mnt/immich";
    environment = {
      IMMICH_TELEMETRY_INCLUDE = "all";
      IMMICH_ALLOW_SETUP = "false";
    };
    settings = {
      library = {
        scan = {
          enabled = true;
          cronExpression = "0 00 * * *";
        };
        watch.enabled = true;
      };
      backup.database = {
        enabled = true;
        cronExpression = "0 05 * * *";
        keepLastAmount = 20;
      };
      metadata.faces.import = true;
      newVersionCheck.enabled = false;
      nightlyTasks = {
        clusterNewFaces = true;
        databaseCleanup = true;
        generateMemories = true;
        missingThumbnails = true;
        syncQuotaUsage = true;
        startTime = "01:00";
      };
      passwordLogin.enabled = true;
      reverseGeocoding.enabled = true;
      storageTemplate = {
        enabled = true;
        hashVerificationEnabled = true;
        template = "{{y}}/{{MM}}/{{dd}}/{{HH}}{{mm}}{{SSS}}_{{filename}}";
      };
    };
  };
}
