let
  danielAtOnion = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPOhOXM61fK+PiqPSD8eZ+cW0ACcl8IeBJO14odVsmVU";
  danielAtMelon = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID8N4zSVA9MvNfdBlloRyFCazPH09qlkyCZ+6xTe2Cce";
  danielAtCucamelon = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGsC8nOkFrvAzgNU/B2LE4ETtioDii+i/P1lV+ksWl6P";
  users = [
    danielAtOnion
    danielAtMelon
    danielAtCucamelon
  ];

  melon = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGfXv9Rj3ehko7lxuR5FEVfp6muQgeVD3s9O5SP3JHDk";
  # bare-metal melon host key (initrd ssh unlock, plan 1.4) — old VM key stays until 3.4
  melonBare = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJjJvE+aM7FdCQcJo/B7BNIw+vHQ6FEbhfKpOASXVbf8";
  onion = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIBpuKeJyjChW46/PGlgXdvAV/suVKaDkWbPEV7SzDDt";
  cucamelon = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP3kSQXEiRArrxyhSp27n2pIRUbxS0khtn4zI/y3kgna";
  systems = [
    melon
    melonBare
    onion
    cucamelon
  ];
in
{
  "wifi.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "user-daniel.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "copyparty-metrics.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "qbittorrent-webui-password.env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "grafana-admin-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "grafana-secret-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "unpoller-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "pumpkin-smb-credentials.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "traefik-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "transmission.credentialsFile.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "pia-vpn.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "pia-credentials.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "meilisearch-masterKey.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "searx-metrics-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "searx-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "searx-daniel-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "airzone-exporter.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "sonarr-api-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "radarr-api-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "lidarr-api-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "prowlarr-api-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "openweathermap-api-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "openweathermap-coords.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "influxdb-admin-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "influxdb-admin-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "influxdb-visibility-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "konnected-influxdb-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "bookorbit-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "konnected-gotify-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "grafana-gotify-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "shelly-metrics.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "forgejo-db-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "forgejo-admin-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "forgejo-runner-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "loki-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "uptime-kuma-db-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "uptime-kuma-db-root-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "uptime-kuma-metrics-password.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "borgmatic-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "anthropic-auth-token.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "grafana-mcp-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "audiomuse-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  # Private keys for the audiomuse postgres mTLS setup (public certs live in
  # generic/server/audiomuse-pg-certs/). Regenerate with
  # scripts/gen-audiomuse-pg-certs.sh.
  "audiomuse-pg-server-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "audiomuse-pg-client-key.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
  "mixarr-env.age" = {
    publicKeys = users ++ systems;
    armor = true;
  };
}
