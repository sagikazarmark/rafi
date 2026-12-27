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
    "public/_headers" = ../worker/_headers;
    "public/assets" = "${web}/public/assets";
    "public/participant/assets" = "${participant}/public/assets";
    "public/participant/fallback.js" = "${participant}/public/fallback.js";
  };
}
