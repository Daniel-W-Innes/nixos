{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  cfg = config.services.bookorbit;
in
{
  # nixpkgs 26.11 added an upstream services.bookorbit (native systemd
  # service + local postgres). This repo's module predates it and keeps
  # bookorbit containerized (pgvector container + bookorbit-net), so
  # disable the upstream module to avoid the duplicate option declaration.
  # Keep as long as bookorbit runs containerized below; remove this line
  # together with the module if bookorbit is ever migrated to the upstream
  # native service (requires migrating postgres data out of the pgvector
  # container and reworking the env secret / traefik target).
  disabledModules = [ "services/web-apps/bookorbit.nix" ];

  options.services.bookorbit = {
    enable = mkEnableOption "BookOrbit digital reading service";

    host = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "The address BookOrbit's web service will listen on.";
    };

    port = mkOption {
      type = types.port;
      default = 23155;
      description = "The port BookOrbit's web service will listen on.";
    };

    libraryPath = mkOption {
      type = types.str;
      description = "The absolute path to your book folder (e.g., your Calibre mount).";
    };

    hostUrl = mkOption {
      type = types.str;
      default = "http://${toString cfg.host}:${toString cfg.port}";
      description = "The primary fully qualified domain or local address for base loops.";
    };

    environmentFile = mkOption {
      type = types.path;
      description = "The absolute path to the encrypted age secret file providing variables.";
    };

    user = mkOption {
      type = types.str;
      default = "media";
      description = "The user to own the BookOrbit files and run the containers as.";
    };

    group = mkOption {
      type = types.str;
      default = "media";
      description = "The group to own the BookOrbit files and run the containers as.";
    };

    readOnly = mkOption {
      type = types.bool;
      default = false;
      description = "Whether to mount the book library as read-only. Enabling this will prevent BookOrbit from modifying your existing Calibre library structure, but may limit some features.";
    };
  };

  config = mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d /var/lib/bookorbit/app 0770 ${cfg.user} ${cfg.group} -"
      "d /var/lib/bookorbit/postgres 0700 999 999 -"
    ];

    systemd.services = {
      init-bookorbit-network =
        let
          inherit (config.virtualisation.oci-containers) backend;
          bin = if backend == "podman" then "${pkgs.podman}/bin/podman" else "${pkgs.docker}/bin/docker";
        in
        {
          description = "Create isolated BookOrbit ${backend} Network";
          after = [ "${backend}.service" ];
          requires = [ "${backend}.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig.Type = "oneshot";
          script = ''
            ${bin} network inspect bookorbit-net >/dev/null 2>&1 || \
            ${bin} network create bookorbit-net
          '';
        };
      "${config.virtualisation.oci-containers.backend}-bookorbit-db" = {
        after = [
          "init-bookorbit-network.service"
        ];
        requires = [
          "init-bookorbit-network.service"
        ];
        # Re-queue the app if its start job was dependency-cancelled while the
        # DB recovered (same rationale as forgejo.nix; 2026-11-03 KVM-pause).
        upholds = [ "${config.virtualisation.oci-containers.backend}-bookorbit-app.service" ];
      };
      "${config.virtualisation.oci-containers.backend}-bookorbit-app" = {
        after = [
          "init-bookorbit-network.service"
        ];
        requires = [
          "init-bookorbit-network.service"
        ];
      };
    };

    virtualisation.oci-containers = {
      containers = {
        bookorbit-db = {
          image = "pgvector/pgvector:pg16";
          environment = {
            POSTGRES_USER = "bookorbit";
            POSTGRES_DB = "bookorbit";
            PGDATA = "/var/lib/postgresql/data/pgdata";
          };
          environmentFiles = [ cfg.environmentFile ];
          volumes = [ "/var/lib/bookorbit/postgres:/var/lib/postgresql/data" ];
          extraOptions = [
            "--network=bookorbit-net"
            # Same reason as forgejo-db (docs/issues/12-postgres-unclean-shutdown.md):
            # podman stop's 10s default can SIGKILL postgres before its shutdown finishes.
            "--stop-timeout=90"
          ];
        };
        bookorbit-app = {
          image = "ghcr.io/bookorbit/bookorbit:latest";
          ports = [ "${toString cfg.port}:3000" ];
          dependsOn = [ "bookorbit-db" ];
          environment = {
            NODE_ENV = "production";
            POSTGRES_HOST = "bookorbit-db";
            POSTGRES_PORT = "5432";
            POSTGRES_USER = "bookorbit";
            POSTGRES_DB = "bookorbit";
            APP_URL = cfg.hostUrl;
            PUID = toString config.users.users.${cfg.user}.uid;
            PGID = toString config.users.groups.${cfg.group}.gid;
          };
          environmentFiles = [ cfg.environmentFile ];
          volumes = [
            "${cfg.libraryPath}:/books:${if cfg.readOnly then "ro" else "rw"}"
            "/var/lib/bookorbit/app:/data"
          ];
          extraOptions = [ "--network=bookorbit-net" ];
        };
      };
    };
  };
}
