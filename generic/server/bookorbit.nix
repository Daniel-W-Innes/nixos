{
  config,
  secretsDir,
  lib,
  ...
}:

{
  age.secrets.bookorbit-env = lib.mkIf config.services.bookorbit.enable {
    file = secretsDir + /bookorbit-env.age;
    owner = "${config.services.bookorbit.user}";
    group = "${config.services.bookorbit.group}";
    mode = "0400";
  };

  services.bookorbit = {
    enable = true;
    libraryPath = "/mnt/references";
    environmentFile = config.age.secrets.bookorbit-env.path;
    readOnly = false;
  };
}
