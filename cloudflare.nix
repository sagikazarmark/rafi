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
  tracked = lib.fileset.gitTracked ./.;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.intersection tracked (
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
  assets = pkgs.runCommand "rafi-worker-assets" { nativeBuildInputs = [ pkgs.just ]; } ''
    mkdir -p apps/{web,participant,worker}
    ${linkFrontends}
    cp ${src}/apps/worker/{justfile,_headers} apps/worker/
    just apps/worker/ _assets
    mv apps/worker/worker-assets "$out"
  '';

  buildWorker = root: args: cf.buildWorker (project workers root // args);
  deployment = cf.buildWorkerDeployment {
    pname = "rafi-cloudflare-deployment";
    inherit version;
    bundles = {
      app = cf.buildWorkerBundle {
        worker = buildWorker ./apps/worker-app {
          env.RAFI_VERSION = version;
          preBuild = linkFrontends;
        };
        inherit assets;
      };
      engine = cf.buildWorkerBundle { worker = buildWorker ./apps/worker-engine { }; };
      live = cf.buildWorkerBundle { worker = buildWorker ./apps/worker-live { }; };
    };
    files = {
      migrations = lib.fileset.toSource {
        root = ./migrations/sqlite;
        fileset = lib.fileset.intersection tracked (
          lib.fileset.fileFilter (file: file.hasExt "sql") ./migrations/sqlite
        );
      };
      "deploy.sh" = ./scripts/cloudflare-deploy.sh;
      VERSION = pkgs.writeText "VERSION" "${version}\n";
    };
  };
in
pkgs.runCommand "rafi-cloudflare-${version}"
  {
    nativeBuildInputs = [ pkgs.just ];
    allowedReferences = [ ];
  }
  ''
    mkdir "$out"
    cp -R ${deployment} "$out/worker"
    cp ${./justfile} justfile
    just _cloudflare-pack "$out"
  ''
