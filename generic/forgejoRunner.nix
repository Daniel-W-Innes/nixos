{
  config,
  secretsDir,
  ...
}:
{
  age.secrets.forgejo-runner-token = {
    file = secretsDir + /forgejo-runner-token.age;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  # Migrated from services.gitea-actions-runner (removed in nixos-26.11).
  # The token secret must contain the raw token (no `TOKEN=` prefix) — the
  # new module reads it via token_url. Fresh uuids (2026-12-12 migration):
  # the daemon registers a new runner on first start; the old
  # /var/lib/gitea-runner registrations go stale in Forgejo.
  services.forgejo-runner = {
    instances."${config.networking.hostName}" = {
      enable = true;
      settings = {
        # NOTE: the docker:// labels are currently broken — podman 5.8.7 rejects
        # the runner's copy of JS actions into /var/run/act ("path escapes from
        # parent", forgejo/runner#1524, #1758). Prefer the native/host labels.
        runner.labels = [
          "debian:docker://docker.io/library/node:lts"
          "ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-22.04"
          "golang:docker://docker.io/golang:1.26.5-alpine3.24"
          "alpine:docker://docker.io/alpine:3.24"
          "native:host"
          "${config.networking.hostName}:host"
        ];
        server.connections.default = {
          url = "https://git.lc.brotherwolf.ca/";
          uuid =
            {
              melon = "08511453-1739-47bd-8e9e-e0b060824170";
              onion = "921cf2ab-403a-4bcc-85a3-3bfdd93d29b0";
            }
            .${config.networking.hostName};
        };
      };
      secrets.server.connections.default.token_url = config.age.secrets.forgejo-runner-token.path;
    };
  };
}
