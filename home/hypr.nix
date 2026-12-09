{ lib, pkgs, ... }:

{
  home.packages = with pkgs; [
    wl-clipboard
    alacritty
    playerctl
    brightnessctl
    pavucontrol
    libqalculate # qalc, for the launcher's >calc mode
  ];
  programs = {
    alacritty = {
      enable = true;
      settings = {
        window.opacity = 0.8;
      };
    };
    quickshell = {
      enable = true;
      configs.main = ./quickshell;
      configs.lock = ./quickshell-lock;
      configs.launcher = ./quickshell/launcher;
      # Deliberately not systemd.enable: the bar stays on exec-once (it is
      # compositor-critical UI). With UWSM, graphical-session.target is active,
      # so the HM unit would work now — but exec-once in hyprland.conf is what
      # selects the config. Kept to document which of the named configs is active.
      activeConfig = "main";
    };
  };
  services.hyprpolkitagent.enable = true;
  services.mako.enable = true;

  # NetworkManager tray applet — the PIA VPN on/off toggle lives in its menu
  # (generic/pia.nix). It renders in the quickshell bar's Tray widget as a
  # StatusNotifierItem (nixpkgs builds nm-applet with ayatana-appindicator).
  # UWSM activates graphical-session.target, so no exec-once needed.
  systemd.user.services.nm-applet = {
    Unit = {
      Description = "NetworkManager applet";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = lib.getExe pkgs.networkmanagerapplet;
      # The applet is referenced only by this unit, so its share/ (which holds
      # the nm-* tray icons under icons/hicolor) is in no profile and every
      # GTK icon lookup fails — the tray shows GTK's purple image-missing
      # placeholder. Point XDG_DATA_DIRS at the applet's icons plus a real
      # hicolor index and the Adwaita fallback theme.
      Environment = [
        "XDG_DATA_DIRS=${pkgs.networkmanagerapplet}/share:${pkgs.hicolor-icon-theme}/share:${pkgs.adwaita-icon-theme}/share:%h/.nix-profile/share:/run/current-system/sw/share"
      ];
    };
    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };
  xdg.configFile = {
    "hypr/hyprland.conf".source = ./hyprland/hyprland.conf;
  };
}
