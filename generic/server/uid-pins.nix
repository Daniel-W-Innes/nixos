{
  # Static uid/gid pins for every melon user that nixpkgs does not already
  # fix. nixpkgs pins radarr/sonarr/lidarr/transmission/postgres/media and
  # grafana/prometheus itself (config.ids.uids), and the nixbld set has
  # explicit uids — those need no entry here.
  #
  # Why: users without an explicit uid are allocated sequentially by
  # update-users-groups.pl and recorded in /var/lib/nixos/uid-map. The map
  # pins them across activations, but ANY change to the user set shifts the
  # sequential allocations under the rsynced state — the 2026-12-30
  # ownership storm after deleting calibre.nix (1.5), which moved
  # jellyfin/immich/navidrome/postgres/caches uids out from under their data
  # (docs/issues/done/19-melon-cutover-mixed-cluster-corruption.md). These pins
  # are the live /etc/passwd values post-recovery (2026-12-30), so the next
  # user-set change (or a fresh install without the uid-map) cannot move
  # anything. Keep them in sync with /etc/passwd when adding services.
  #
  # systemd-oom and wpa_supplicant also pin `group`: nixpkgs defines these
  # users (group + isSystemUser) only when systemd.oomd / networking.wireless
  # are enabled, and the VM test force-disables oomd (tests/vm-test-module.nix).
  # A uid-only def then trips the 26.05 "group is unset" assertion.
  users.groups = {
    avahi.gid = 999;
    dawarich.gid = 998;
    dhcpcd.gid = 997;
    forgejo.gid = 996;
    influxdb2.gid = 994;
    loki.gid = 993;
    meilisearch.gid = 992;
    node-exporter.gid = 991;
    nscd.gid = 990;
    process-exporter.gid = 986;
    readarr.gid = 985;
    redis-dawarich.gid = 984;
    redis-immich.gid = 983;
    searx.gid = 981;
    sshd.gid = 979;
    systemd-oom.gid = 977;
    traefik.gid = 976;
    unpoller-exporter.gid = 975;
    uptime-kuma.gid = 974;
    wpa_supplicant.gid = 973;
  };

  users.users = {
    avahi.uid = 999;
    daniel.uid = 1000;
    dawarich.uid = 998;
    dhcpcd.uid = 997;
    forgejo.uid = 996;
    immich.uid = 995;
    influxdb2.uid = 994;
    jellyfin.uid = 993;
    loki.uid = 992;
    meilisearch.uid = 991;
    navidrome.uid = 989;
    nm-iodine.uid = 988;
    node-exporter.uid = 987;
    nscd.uid = 986;
    process-exporter.uid = 985;
    readarr.uid = 984;
    redis-dawarich.uid = 983;
    redis-immich.uid = 982;
    searx.uid = 981;
    sshd.uid = 980;
    systemd-oom.uid = 979;
    systemd-oom.group = "systemd-oom";
    traefik.uid = 978;
    unpoller-exporter.uid = 977;
    uptime-kuma.uid = 976;
    wpa_supplicant.uid = 975;
    wpa_supplicant.group = "wpa_supplicant";
  };
}
