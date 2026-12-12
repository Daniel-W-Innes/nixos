_: {
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    nssmdns6 = true;
    openFirewall = true;
    # nixos-26.11: the publish.* options moved into the freeform settings
    # tree; publishing itself is on by default.
    settings.publish = {
      publish-addresses = true;
      publish-domain = true;
      publish-workstation = true;
      # publish.userServices = true (which also implied addresses=true).
      disable-user-service-publishing = false;
    };
  };
}
