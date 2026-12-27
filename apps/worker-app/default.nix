{
  buildWorker,
  buildWorkerBundle,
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

  files = {
    "assets/_headers" = ../worker/_headers;
    "assets/assets" = "${web}/public/assets";
    "assets/participant/assets" = "${participant}/public/assets";
    "assets/participant/fallback.js" = "${participant}/public/fallback.js";
  };
}
