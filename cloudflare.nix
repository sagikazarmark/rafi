{
  pkgs,
  lib,
  dioxus,
  workers,
  version,
}:
let
  tools = {
    inherit pkgs;
    lockFile = ./Cargo.lock;
  };
  dx = dioxus.lib.platformFromCargoLock tools;
  cf = workers.lib.platformFromCargoLock tools;

  # Keep docs, CI and other non-workspace changes out of the Rust build inputs.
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
    nativeBuildInputs = [ pkgs.nodejs ];
    preBuild = ''
      ln -s ${nodeModules}/node_modules apps/web/node_modules
      export PATH="${nodeModules}/node_modules/.bin:$PATH"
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
  # Reproducible archive without a leading directory: installations unpack into worker/.
  tarball = pkgs.runCommand "worker.tar.gz" { allowedReferences = [ ]; } ''
    tar -C ${deployment} \
      --sort=name --mtime="@$SOURCE_DATE_EPOCH" \
      --owner=0 --group=0 --numeric-owner --mode=u+rwX,go=rX \
      --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
      --use-compress-program="gzip -9 -n" \
      -cf "$out" VERSION app deploy.sh engine live migrations
  '';
in
pkgs.linkFarm "rafi-cloudflare-${version}" {
  worker = deployment;
  "worker.tar.gz" = tarball;
}
