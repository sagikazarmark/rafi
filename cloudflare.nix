{
  pkgs,
  lib,
  dioxus,
  workers,
  version,
  tailwindCli,
}:
let
  tools = {
    inherit pkgs;
    lockFile = ./Cargo.lock;
  };
  dx = dioxus.lib.platformFromCargoLock (tools // { inherit tailwindCli; });
  cf = workers.lib.platformFromCargoLock tools;

  # Only workspace sources, never local builds, node_modules or .dev.vars.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.intersection (lib.fileset.gitTracked ./.) (
      lib.fileset.unions [
        ./Cargo.toml
        ./Cargo.lock
        ./apps
        ./crates
        ./testbeds
        ./migrations
      ]
    );
  };
  project =
    builder: root:
    builder.lib.projectArgs {
      inherit root;
      workspace = ./.;
      cargoLock.outputHashes."dioxus-primitives-0.0.1" =
        "sha256-xkrKRdeqOqJjMxruNeaKXcJempSx/JkkooxPgvyq5PU=";
    }
    // {
      inherit src;
    };

  frontend = root: args: dx.buildDioxusBundle (project dioxus root // { fullstack = false; } // args);
  participant = frontend ./apps/participant { injectLoadingScripts = false; };
  nodeModules = pkgs.importNpmLock.buildNodeModules {
    npmRoot = ./apps/web;
    inherit (pkgs) nodejs;
  };
  web = frontend ./apps/web {
    preBuild = ''
      ln -s ${nodeModules}/node_modules apps/web/node_modules
    '';
  };

  # include_str! embeds the shell and loader with the final hashed asset names.
  # Assemble Workers Assets from those very same builds.
  linkFrontends = ''
    ln -s ${web} apps/web/build
    ln -s ${participant} apps/participant/build
  '';
  worker = root: args: cf.buildWorker (project workers root // args);
  app = worker ./apps/worker-app {
    env.RAFI_VERSION = version;
    preBuild = linkFrontends;
  };
  engine = worker ./apps/worker-engine { };
  live = worker ./apps/worker-live { };
in
pkgs.runCommand "rafi-cloudflare-${version}"
  {
    nativeBuildInputs = [ pkgs.just ];
    allowedReferences = [ ];
  }
  ''
    mkdir -p apps/{web,participant,worker} "$out/worker"/{app,engine,live,migrations}
    ${linkFrontends}
    cp ${src}/apps/worker/{justfile,_headers} apps/worker/
    just apps/worker/ _assets
    mv apps/worker/worker-assets "$out/worker/app/assets"
    cp ${app}/index{.js,_bg.wasm} "$out/worker/app/"
    cp ${engine}/index{.js,_bg.wasm} "$out/worker/engine/"
    cp ${live}/index{.js,_bg.wasm} "$out/worker/live/"
    cp ${src}/migrations/sqlite/*.sql "$out/worker/migrations/"
    install -m755 ${./scripts/cloudflare-deploy.sh} "$out/worker/deploy.sh"
    echo ${version} > "$out/worker/VERSION"
    cp ${./justfile} justfile
    just _cloudflare-pack "$out"
  ''
