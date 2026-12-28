{
  # uid/gid anchor for the media-tree consumers (transmission 70:987, the arr
  # stack, navidrome/jellyfin, immich 979:987, bookorbit 990:987). Stays even
  # though the CIFS mounts are gone — the pool-backed mounts need the same ids
  # for the 2.9 ownership pass.
  users.groups.media = {
    gid = 987;
  };
  users.users.media = {
    isSystemUser = true;
    uid = 990;
    group = "media";
  };
}
