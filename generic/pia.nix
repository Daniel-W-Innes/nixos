# PIA (Private Internet Access) on the desktop via NetworkManager + the
# nm-applet tray GUI.
#
# melon runs the same PIA account inside a vpn-confinement namespace for
# transmission (generic/server/arr.nix). On onion the VPN is host-wide and
# toggled manually from the tray: click the nm-applet icon in the quickshell
# bar (Tray widget, StatusNotifierItem) and the connection appears in the VPN
# submenu — connect/disconnect there. autoconnect is off, so nothing tunnels
# unless the user switches it on.
#
# The secrets are shared with melon (secrets/secrets.nix encrypts both to
# every host): pia-vpn.age is PIA's .ovpn, pia-credentials.age is two lines,
# username then password. pia-nm-profile.service re-imports the .ovpn into an
# NM keyfile profile at boot and whenever the secrets change: the X- unit key
# below hashes the encrypted .age files, so regenerating them changes the
# unit definition and switch-to-configuration restarts it on the next switch
# (restartTriggers contents are NOT compared by the ng switcher, only unit
# definitions). Endpoints rotate (docs/issues/18-pia-endpoint-rotation-tunnel-
# outage.md), so the profile must always track the current .ovpn.
#
# Known limitations:
# - No kill switch: IPv6 (which PIA does not carry) is disabled on the
#   tunnel, but the physical link's IPv6 can still leak around it, and a
#   dropped tunnel falls back to the plain route. nm-applet shows the state;
#   enforce with routing rules if that ever matters.
# - Re-importing disconnects an active tunnel (switch while connected).
# - Import drops ovpn options the NM plugin cannot express (e.g. tun-mtu) —
#   revisit if throughput stalls like melon's did.
{
  config,
  pkgs,
  secretsDir,
  ...
}:

{
  age.secrets.pia-vpn = {
    file = secretsDir + /pia-vpn.age;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  age.secrets.pia-credentials = {
    file = secretsDir + /pia-credentials.age;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  networking.networkmanager.plugins = [ pkgs.networkmanager-openvpn ];

  # The tray icon: the SNI item only carries an icon NAME (nm-device-wired,
  # nm-vpn-connection, ...) and the quickshell bar resolves it against its
  # own XDG_DATA_DIRS, which is frozen at session start. The only entry that
  # updates in place on every switch is the system profile, so the applet's
  # share/icons/hicolor must be aggregated here. home.packages does NOT work:
  # HM delivers package share/ via a per-generation store path (`-desktops`)
  # that a running session never sees, and ~/.nix-profile is dangling on
  # this machine (verified 2026-12-09). After a switch, restart nm-applet so
  # the item re-registers and the bar re-resolves the name.
  environment.systemPackages = [ pkgs.networkmanagerapplet ];

  systemd.services.pia-nm-profile = {
    description = "Import the PIA OpenVPN profile into NetworkManager";
    wantedBy = [ "multi-user.target" ];
    after = [ "NetworkManager.service" ];
    requires = [ "NetworkManager.service" ];

    # Changes when the encrypted secrets change, so the switch restarts this
    # unit (and re-imports the profile) after the secrets are regenerated.
    # X- keys are ignored by systemd.
    unitConfig.X-PiaSecretsHash =
      builtins.hashFile "sha256" (secretsDir + /pia-vpn.age)
      + "-"
      + builtins.hashFile "sha256" (secretsDir + /pia-credentials.age);

    # gawk: not in the default NixOS service PATH (coreutils/sed/grep are).
    path = [
      pkgs.networkmanager
      pkgs.gawk
    ];

    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 60;
    };

    script = ''
      set -euo pipefail
      umask 077

      user=$(sed -n '1p' ${config.age.secrets.pia-credentials.path})
      pass=$(sed -n '2p' ${config.age.secrets.pia-credentials.path})

      # Delete + re-import so the profile mirrors PIA's current .ovpn.
      nmcli connection delete pia-vpn >/dev/null 2>&1 || true
      nmcli connection import type openvpn file ${config.age.secrets.pia-vpn.path}

      profile=/etc/NetworkManager/system-connections/pia-vpn.nmconnection
      test -f "$profile"

      # Import leaves the username/password unset (there is no secret agent
      # on this machine); inject them straight into the keyfile. The plugin
      # layout is strict: username is a regular [vpn] data item (putting it
      # in [vpn-secrets] makes the connect fail with BadArguments "property
      # username invalid or not supported", verified 2026-12-09), only the
      # password is a secret — [vpn-secrets] plus password-flags=0 in [vpn].
      # NM's keyfile reader accepts [vpn-secrets] in a 0600 root-owned file.
      # Also force autoconnect off (only the tray toggle connects) and IPv6
      # off (PIA carries none). This must be a single file edit: a separate
      # `nmcli modify` after the rename could race NM's inotify reload and
      # rewrite the file without the secrets.
      tmp=$(mktemp)
      awk -v u="$user" -v p="$pass" '
        /^\[vpn-secrets\]$/ { in_secrets = 1; next }
        /^\[/ {
          # Flush autoconnect=false before leaving [connection] if the
          # section had no autoconnect line (INI: it stays in the section).
          if (in_connection && !conn_done) print "autoconnect=false"
          in_secrets = 0
          in_connection = ($0 == "[connection]")
          sec = $0
        }
        in_secrets { next }
        /^username=/ || /^password=/ || /^(username|password)-flags=/ { next }
        sec == "[connection]" && /^autoconnect=/ { print "autoconnect=false"; conn_done = 1; next }
        sec == "[ipv6]" && /^method=/ { print "method=disabled"; next }
        { print }
        sec == "[vpn]" && !vpn_done && $0 == "[vpn]" {
          print "username=" u
          print "password-flags=0"
          vpn_done = 1
        }
        /^\[ipv6\]$/ { have_ipv6 = 1 }
        END {
          if (in_connection && !conn_done) print "autoconnect=false"
          if (!vpn_done) {
            print "[vpn]"
            print "username=" u
            print "password-flags=0"
          }
          if (!have_ipv6) {
            print "[ipv6]"
            print "method=disabled"
          }
          print "[vpn-secrets]"
          print "password=" p
        }
      ' "$profile" > "$tmp"
      chmod 600 "$tmp"
      mv "$tmp" "$profile"

      # NM can miss the inotify event on the rename if it happens while NM is
      # still starting (the unit runs right after NetworkManager.service);
      # force a re-read from disk so the injected secrets/autoconnect land.
      nmcli connection reload
      nmcli -g connection.id connection show pia-vpn
    '';
  };
}
