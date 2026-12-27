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

  # Cloudflare compresses at the edge. Leave precompression to native builds.
  frontend =
    name: args:
    dx.buildDioxusBundle (
      project dioxus (./apps + "/${name}")
      // {
        fullstack = false;
        postPatch = ''
          substituteInPlace apps/${name}/Dioxus.toml \
            --replace-fail 'pre_compress = true' 'pre_compress = false'
        '';
      }
      // args
    );
  participant = frontend "participant" { injectLoadingScripts = false; };
  nodeModules = pkgs.importNpmLock.buildNodeModules {
    npmRoot = ./apps/web;
    inherit (pkgs) nodejs;
  };
  web = frontend "web" {
    preBuild = ''
      ln -s ${nodeModules}/node_modules apps/web/node_modules
    '';
  };

  buildWorker = root: args: cf.buildWorker (project workers root // args);
  deployment = cf.buildWorkerDeployment {
    pname = "rafi-cloudflare-deployment";
    inherit version;
    bundles = {
      app = cf.buildWorkerBundle {
        worker = buildWorker ./apps/worker-app {
          env.RAFI_VERSION = version;
          # include_str! embeds each public/index.html with its hashed asset names.
          preBuild = ''
            ln -s ${web} apps/web/build
            ln -s ${participant} apps/participant/build
          '';
        };
        files = {
          "assets/_headers" = ./apps/worker/_headers;
          "assets/assets" = "${web}/public/assets";
          "assets/participant/assets" = "${participant}/public/assets";
          "assets/participant/fallback.js" = "${participant}/public/fallback.js";
        };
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
  tarball = pkgs.runCommand "worker.tar.gz" { allowedReferences = [ ]; } ''
    bash ${./scripts/cloudflare-pack.sh} ${deployment} "$out"
  '';
in
pkgs.linkFarm "rafi-cloudflare-${version}" {
  worker = deployment;
  "worker.tar.gz" = tarball;
}
