{
  buildWorker,
  buildWorkerBundle,
  linkFarm,
  web,
  participant,
  version,
}:

buildWorkerBundle {
  worker = buildWorker ./. {
    env.RAFI_VERSION = version;
    # include_str! embeds each public/index.html with its hashed asset names.
    preBuild = ''
      ln -s ${web} apps/web/build
      ln -s ${participant} apps/participant/build
    '';
  };

  assets = linkFarm "rafi-public" {
    _headers = ../worker/_headers;
    assets = "${web}/public/assets";
    "participant/assets" = "${participant}/public/assets";
    "participant/fallback.js" = "${participant}/public/fallback.js";
  };
}
