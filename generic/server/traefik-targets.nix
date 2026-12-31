{ config, ... }:

let
  pingHealthCheck = {
    path = "/ping";
    interval = "10s";
  };

  readyHealthCheck = {
    path = "/-/ready";
    interval = "10s";
  };

  lokiHealthCheck = {
    path = "/ready";
    interval = "10s";
  };

  healthHealthCheck = {
    path = "/health";
    interval = "10s";
  };

  mkArrData =
    service:
    let
      serviceConfig = config.services.${service};
    in
    {
      inherit (serviceConfig) enable;
      inherit (serviceConfig.settings.server) port;
      healthCheck = pingHealthCheck;
    };

  arrTargetData = builtins.listToAttrs (
    map
      (name: {
        inherit name;
        value = mkArrData name;
      })
      [
        "prowlarr"
        "radarr"
        "sonarr"
        "lidarr"
        "readarr"
      ]
  );
in
{
  calibre = {
    inherit (config.services.calibre-server) enable host port;
  };
  bookorbit = {
    inherit (config.services.bookorbit) enable host port;
  };
  blunderbase = {
    # oci-container in ./blunderbase.nix, unconditionally enabled.
    enable = true;
    port = 8765;
    healthCheck = healthHealthCheck;
  };
  jellyfin = {
    inherit (config.services.jellyfin) enable;
    # The NixOS jellyfin module does not expose its HTTP port as a configurable option.
    port = 8096;
    healthCheck = healthHealthCheck;
  };
  prometheus =
    let
      host = config.services.prometheus.listenAddress;
      inherit (config.services.prometheus) enable port;
    in
    {
      inherit enable host port;
      healthCheck = readyHealthCheck;
    };
  grafana =
    let
      inherit (config.services.grafana) enable;
      host = config.services.grafana.settings.server.http_addr;
      port = config.services.grafana.settings.server.http_port;
    in
    {
      inherit enable host port;
      healthCheck = readyHealthCheck;
    };
  dawarich =
    let
      inherit (config.services.dawarich) enable;
      port = config.services.dawarich.webPort;
    in
    {
      inherit enable port;
    };
  transmission =
    let
      inherit (config.services.transmission) enable;
      host = config.services.transmission.settings.rpc-bind-address;
      port = config.services.transmission.settings.rpc-port;
    in
    {
      inherit enable host port;
    };
  navidrome =
    let
      inherit (config.services.navidrome) enable;
      host = config.services.navidrome.settings.Address;
      port = config.services.navidrome.settings.Port;
    in
    {
      inherit enable host port;
      healthCheck = {
        # /rest/ping answers 200 even with a broken DB (Subsonic error XML), so
        # this only catches a dead HTTP server — the DB-level signal is the
        # navidrome-no-admin-user rule in visibility.nix (2026-12-31 incident).
        path = "/rest/ping";
        interval = "10s";
      };
    };
  audiomuse = {
    inherit (config.services.audiomuse) enable port;
    healthCheck = {
      path = "/api/health";
      interval = "10s";
    };
  };
  mixarr = {
    inherit (config.services.mixarr) enable port;
  };
  immich = {
    inherit (config.services.immich) enable host port;
    healthCheck = {
      path = "/api/server/ping";
      interval = "10s";
    };
  };
  meilisearch =
    let
      inherit (config.services.meilisearch) enable;
      host = config.services.meilisearch.listenAddress;
      port = config.services.meilisearch.listenPort;
    in
    {
      inherit enable host port;
    };
  meilisearch-ui = {
    inherit (config.services.meilisearch) enable;
    port = 24900;
  };
  searx = {
    inherit (config.services.searx) enable;
    port = 8888;
  };
  influx = {
    inherit (config.services.influxdb2) enable;
    port = 8086;
  };
  gotify = {
    inherit (config.services.gotify) enable;
    port = 60266;
    healthCheck = healthHealthCheck;
  };
  alertmanager = {
    inherit (config.services.prometheus.alertmanager) enable port;
    healthCheck = readyHealthCheck;
  };
  git = {
    inherit (config.services.forgejo) enable;
    port = config.services.forgejo.settings.server.HTTP_PORT;
    healthCheck = pingHealthCheck;
  };
  loki = {
    inherit (config.services.loki) enable;
    port = config.services.loki.configuration.server.http_listen_port;
    healthCheck = lokiHealthCheck;
    middleware = "loki-auth";
  };
  uptime = {
    enable = config.services.uptime-kuma.enable;
    port = 3001;
  };
}
// arrTargetData
