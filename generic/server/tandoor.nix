{
  config,
  lib,
  pkgs,
  secretsDir,
  ...
}:

{
  age.secrets.tandoor-env = {
    file = secretsDir + /tandoor-env.age;
    owner = "tandoor_recipes";
    group = "tandoor_recipes";
    mode = "0400";
  };

  services.tandoor-recipes = {
    enable = true;
    # 8043, not the module's default 8080: traefik's prometheus metrics
    # endpoint owns localhost:8080 on this host.
    address = "127.0.0.1";
    port = 8043;
    # Share melon's host postgres (17.x, owns 5432) with dawarich and immich.
    # Declaring enable here (not relying on the dawarich module) makes this
    # module self-sufficient; createLocally would re-declare the same thing
    # and its ensure* setup is spelled out below instead.
    database.createLocally = false;
    extraConfig = {
      # The module defaults ALLOWED_HOSTS to the bind address, which would
      # make Django reject every request routed through traefik
      # (Host: tandoor.lc.brotherwolf.ca).
      ALLOWED_HOSTS = "tandoor.lc.brotherwolf.ca";
      CSRF_TRUSTED_ORIGINS = "https://tandoor.lc.brotherwolf.ca";
      # stateVersion 25.11: the module only auto-sets MEDIA_ROOT on >= 26.05,
      # and the Django default would land media in the read-only store.
      MEDIA_ROOT = "/var/lib/tandoor-recipes/media";
      DB_ENGINE = "django.db.backends.postgresql";
      # Unix socket + peer auth: the unit runs as tandoor_recipes and the
      # module already bind-mounts /run/postgresql read-only, so no password
      # crosses an env file.
      POSTGRES_HOST = "/run/postgresql";
      POSTGRES_DB = "tandoor_recipes";
      POSTGRES_USER = "tandoor_recipes";
    };
  };

  services.postgresql = {
    enable = true;
    ensureDatabases = [ "tandoor_recipes" ];
    ensureUsers = [
      {
        name = "tandoor_recipes";
        ensureDBOwnership = true;
      }
    ];
  };

  systemd.services.tandoor-recipes = {
    # The nixpkgs module has no secret option and tandoor 2.7 reads
    # SECRET_KEY only from the environment, so the agenix env file is wired
    # in at the unit level.
    serviceConfig.EnvironmentFile = [ config.age.secrets.tandoor-env.path ];

    # The module sets GUNICORN_CMD_ARGS to only --bind=..., leaving gunicorn
    # on its defaults: one sync worker and a 30s request timeout. The
    # 2026-11-29 open-data import ran past 30s, the master aborted the worker
    # mid-commit (WORKER TIMEOUT -> handle_abort -> SystemExit), and postgres
    # rolled the whole import back. Override through the environment attrset
    # (serialized with quoting, same channel as the module's own vars), NOT
    # serviceConfig.Environment: that list is written verbatim and systemd
    # splits unquoted Environment= values on whitespace, silently dropping
    # "--timeout=600" and "--workers=2" as invalid variable assignments (the
    # first attempt at this fix did exactly that and the import kept dying).
    environment.GUNICORN_CMD_ARGS = lib.mkForce "--bind=${config.services.tandoor-recipes.address}:${toString config.services.tandoor-recipes.port} --timeout=600 --workers=2";

    # postgresql.target, not postgresql.service: a Requires on the service
    # would leave tandoor dependency-failed if postgres ever restarts
    # (the forgejo lesson, docs/reports/2026-09-27-forgejo-dependency-outage.md).
    after = [ "postgresql.target" ];
    requires = [ "postgresql.target" ];
  };

  # melon's /var is not in any borgmatic scope (onion only backs up onion),
  # so services on melon dump themselves (forgejo, immich). Peer auth needs
  # this to run as the tandoor_recipes user, which also owns the StateDirectory.
  systemd.services.tandoor-backup = {
    description = "Back up the tandoor_recipes postgres database";
    after = [ "postgresql.service" ];
    wants = [ "postgresql.service" ];
    startAt = "02:45";
    path = [
      pkgs.postgresql # pg_dump
      pkgs.zstd
      pkgs.coreutils # date, ls, sort, head, xargs, rm, mkdir
    ];
    serviceConfig = {
      Type = "oneshot";
      User = "tandoor_recipes";
      Group = "tandoor_recipes";
    };
    script = ''
      set -euo pipefail
      umask 077
      backup_dir=/var/lib/tandoor-recipes/backups
      mkdir -p "$backup_dir"
      pg_dump -Fc tandoor_recipes \
        | zstd -q -o "$backup_dir/tandoor-$(date +%F).dump.zst"
      # Keep the last 14 dumps.
      ls -1 "$backup_dir"/tandoor-*.dump.zst | sort | head -n -14 | xargs -r rm --
    '';
  };
}
