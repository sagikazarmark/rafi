{
  pkgs,
  lib,
  config,
  inputs,
  ...
}:

# `devenv up` runs Rafi locally, with live reload (see docs/development/getting-started.md):
#
#   devenv up                     # natively: Restate, the engine, the server and `dx serve`
#   devenv --profile mock up      # the same, offline: the mock drand chain
#   devenv --profile workers up   # on Cloudflare Workers, under `wrangler dev`
#   devenv --profile artifact up  # the Nix release's three Workers, under `wrangler dev`
#   devenv --profile clerk up     # with Clerk instead of dev auth (combines with the others)

let
  cfg = config.rafi;

  root = config.devenv.root;
  state = config.devenv.state;
  port = name: config.processes.${name}.ports.http.value;

  # The server's port, which `dx serve` proxies to: apps/web/Dioxus.toml names it, and dx has no way to take
  # it from the environment. Allocated so that devenv reserves it (`dx serve` and the others don't get it);
  # anything else holding it stops `devenv up`, rather than leaving the proxy pointing at it.
  serverPort = 8788;
  rafiPort = lib.throwIfNot (port "rafi" == serverPort) ''
    rafi: port ${toString serverPort} is taken, and apps/web/Dioxus.toml proxies the web app's server paths to it.
    Stop what is listening on it (`lsof -nP -iTCP:${toString serverPort} -sTCP:LISTEN`), then `devenv up` again.
  '' serverPort;

  restateIngressUrl = "http://127.0.0.1:${toString (port "restate")}";

  # The app and the engine write the same SQLite file.
  databaseUrl = "sqlite://${state}/rafi.db";

  # Dev auth, or Clerk (the clerk profile) with the keys from .env. Both keys
  # are the server's: it tells the web app how to sign in at runtime
  # (/config.js), so the web app is built the same way either way.
  requireClerkKeys = lib.optionalString cfg.clerk ''
    : "''${CLERK_PUBLISHABLE_KEY:?the clerk profile needs CLERK_PUBLISHABLE_KEY (in .env)}"
    : "''${CLERK_SECRET_KEY:?the clerk profile needs CLERK_SECRET_KEY (in .env)}"
  '';

  # `cargo run`, restarted when the Rust code changes.
  rustWatch = app: {
    paths = [
      app
      ./crates
      ./migrations
      ./Cargo.lock
    ];
    extensions = [
      "rs"
      "toml"
      "sql"
      "lock"
    ];
  };

  # Placeholder terms and privacy notice, so /terms and /privacy show a whole
  # document in development: the server reads them from RAFI_DOCS_DIR, the
  # Worker from legal/ among its static files.
  legalFixtures = "${root}/testdata/legal";

  features = lib.optionalString cfg.mockDrand " --features mock-drand";
  # The server allows RAFI_DEV_AUTH only when built with `dev`.
  rafiFeatures = " --features dev" + lib.optionalString cfg.mockDrand ",mock-drand";

  # The Workers' static files (apps/worker/worker-assets) are rebuilt when their
  # sources change, or when something else rebuilt them (scripts/workers-check.sh):
  # the stamp records the build.
  appAssets = "apps/worker/worker-assets";
  # The web app's index.html, which the Worker compiles in (not among the
  # static files); `just assets` copies _headers in last, so it marks a build.
  webShell = "apps/web/build/public/index.html";
  appAssetsStamp = "target/app-assets.stamp";
  appAssetsSources = [
    "apps/web/src"
    "apps/web/assets"
    "apps/web/index.html"
    "apps/web/tailwind.css"
    "apps/web/Cargo.toml"
    "apps/web/Dioxus.toml"
    "apps/participant/src"
    "apps/participant/public"
    "apps/participant/index.html"
    "apps/participant/Cargo.toml"
    "apps/participant/Dioxus.toml"
    "apps/worker/_headers"
    "testdata/legal"
    "crates"
    "Cargo.lock"
  ];
in
{
  options.rafi = {
    version = lib.mkOption {
      type = lib.types.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+";
      default = "0.0.0";
      description = "Release version compiled into the Cloudflare artifact.";
    };

    stack = lib.mkOption {
      type = lib.types.enum [
        "native"
        "workers"
        "artifact"
      ];
      default = "native";
      description = "What `devenv up` runs: native binaries, the combined dev Worker or the Cloudflare release.";
    };

    mockDrand = lib.mkEnableOption "the mock drand chain (offline; draws are not verifiable)";

    clerk = lib.mkEnableOption "Clerk instead of dev auth, with CLERK_PUBLISHABLE_KEY and CLERK_SECRET_KEY from .env";
  };

  config = lib.mkMerge [
    {
      dotenv.enable = true;

      outputs =
        let
          inherit (cfg) version;
          builders = import ./nix/builders.nix {
            inherit pkgs lib;
            inherit (inputs) dioxus workers;
          };
          inherit (builders)
            buildFrontend
            buildWorker
            buildWorkerBundle
            buildWorkerDeployment
            buildWorkerTarball
            trackedSource
            ;

          nodeModules = pkgs.importNpmLock.buildNodeModules {
            npmRoot = ./apps/web;
            inherit (pkgs) nodejs;
          };
          web = buildFrontend ./apps/web {
            nativeBuildInputs = [ pkgs.nodejs ];
            preBuild = ''
              ln -s ${nodeModules}/node_modules apps/web/node_modules
              export PATH="${nodeModules}/node_modules/.bin:$PATH"
            '';
          };
          participant = buildFrontend ./apps/participant { injectLoadingScripts = false; };

          # include_str! embeds each public/index.html with its hashed asset names.
          app = buildWorker ./apps/worker-app {
            env.RAFI_VERSION = version;
            preBuild = ''
              ln -s ${web} apps/web/build
              ln -s ${participant} apps/participant/build
            '';
          };
          engine = buildWorker ./apps/worker-engine { };
          live = buildWorker ./apps/worker-live { };

          deployment = buildWorkerDeployment {
            pname = "rafi-cloudflare-deployment";
            inherit version;
            bundles = {
              app = buildWorkerBundle {
                worker = app;
                files = {
                  "assets/_headers" = ./apps/worker/_headers;
                  "assets/assets" = "${web}/public/assets";
                  "assets/participant/assets" = "${participant}/public/assets";
                  "assets/participant/fallback.js" = "${participant}/public/fallback.js";
                };
              };
              engine = buildWorkerBundle { worker = engine; };
              live = buildWorkerBundle { worker = live; };
            };
            files = {
              migrations = trackedSource ./migrations/sqlite (
                lib.fileset.fileFilter (file: file.hasExt "sql") ./migrations/sqlite
              );
              "deploy.sh" = ./scripts/cloudflare-deploy.sh;
              VERSION = pkgs.writeText "VERSION" "${version}\n";
            };
          };
          tarball = buildWorkerTarball deployment;
        in
        {
          cloudflare = pkgs.linkFarm "rafi-cloudflare-${version}" {
            worker = deployment;
            "worker.tar.gz" = tarball;
          };
          release = pkgs.mkReleaseArtifacts {
            name = "rafi";
            inherit version;
            artifacts."worker.tar.gz" = tarball;
          };
        };

      packages = with pkgs; [
        just

        cargo-audit
        cargo-deny

        lld

        # Rafi
        python3 # tools/verify.py
        sqlite
        jq # scripts/cloudflare-deploy.sh (a release's deploy.sh), its checks and the tarball check
        gzip # precompressed variants of the participant page and the web app
        brotli
      ];

      dioxus = {
        enable = true;
      };

      worker-build = {
        enable = true;
      };

      # Cloudflare Workers: wrangler dev, D1 migrations, deploys
      wrangler = {
        enable = true;
      };

      browsers = {
        chrome.enable = true;
      };

      languages = {
        rust = {
          enable = true;
          channel = "stable";
          targets = [ "wasm32-unknown-unknown" ];
        };

        # npm puts the Tailwind CLI on PATH for dx and installs daisyUI.
        javascript = {
          enable = true;
          directory = "${root}/apps/web";
          npm.enable = true;
          npm.install.enable = cfg.stack != "artifact";
        };
      };

      services.restate = {
        enable = true;
        package = pkgs.restate-bin;
      };

      # The end-to-end tests start their own restate-server.
      env.RESTATE_SERVER_BIN = lib.getExe' config.services.restate.package "restate-server";

      profiles = {
        mock.module = {
          rafi.mockDrand = true;
        };

        workers.module = {
          rafi.stack = "workers";
        };

        artifact.module = {
          rafi.stack = "artifact";
        };

        clerk.module = {
          rafi.clerk = true;
        };
      };
    }

    (lib.mkIf (cfg.stack == "native") {
      # The participant build (apps/participant/build/public), rebuilt when its
      # sources change. The server serves the directory as it is, and compiles
      # its loader in, so it starts after the build and restarts on a new one.
      processes.participant = {
        exec = "just apps/participant/ build";
        cwd = root;
        # Not apps/participant itself: the build writes apps/participant/build.
        watch.paths = [
          ./apps/participant/src
          ./apps/participant/public
          ./apps/participant/index.html
          ./apps/participant/Cargo.toml
          ./apps/participant/Dioxus.toml
          ./crates/live-client
        ];
        restart.on = "never";
      };

      # The server. `dx serve` proxies the server's paths to it (apps/web/Dioxus.toml).
      processes.rafi = {
        exec = ''
          ${requireClerkKeys}
          # The fixture legal documents, unless .env names others (an installation's own).
          export RAFI_DOCS_DIR="''${RAFI_DOCS_DIR:-${legalFixtures}}"
          exec cargo run -p rafi${rafiFeatures}
        '';
        cwd = root;
        ports.http.allocate = serverPort;
        env = {
          RAFI_PUBLIC_URL = "http://localhost:${toString (port "dioxus")}";
          RAFI_DATABASE_URL = databaseUrl;
          RESTATE_INGRESS_URL = restateIngressUrl;
          PORT = toString rafiPort;
        }
        // lib.optionalAttrs (!cfg.clerk) {
          RAFI_DEV_AUTH = "1";
        }
        // lib.optionalAttrs cfg.mockDrand {
          RAFI_DRAND_CHAIN = "mock";
        };
        ready.exec = "curl -fsS -o /dev/null http://127.0.0.1:${toString rafiPort}/healthz";
        # After the participant build, whose loader `cargo run` compiles in;
        # and again on a new one.
        after = [ "devenv:processes:participant@completed" ];
        watch =
          let
            rust = rustWatch ./apps/rafi;
          in
          rust
          // {
            paths = rust.paths ++ [ "${root}/apps/participant/build" ];
            extensions = rust.extensions ++ [ "html" ];
          };
      };

      # The raffle engine.
      processes.engine = {
        exec = "exec cargo run -p rafi-restate${features}";
        cwd = root;
        ports.http.allocate = 9080;
        env = {
          RAFI_RESTATE_ENDPOINT__LISTENER = "127.0.0.1:${toString (port "engine")}";
          # Loopback, Restate alone: no request signing in development.
          RAFI_RESTATE_ENDPOINT__INSECURE = "true";
          RAFI_RESTATE_DATABASE__URL = databaseUrl;
        }
        // lib.optionalAttrs cfg.mockDrand {
          RAFI_RESTATE_DRAND__MOCK = "true";
        };
        watch = rustWatch ./apps/restate;
      };

      services.restate.deployments.engine = {
        uri = "http://127.0.0.1:${toString (port "engine")}";
        after = [ "devenv:processes:engine" ];
      };

      # The web app, with hot reload. `/config.js` is proxied to the server
      # (apps/web/Dioxus.toml), so sign-in follows the server's mode.
      dioxus.serve = {
        enable = true;
        directory = "apps/web";
        # Allocated from 8787 up, after the server's port (`seq` evaluates that first): with 8787 taken, devenv
        # would otherwise hand `dx serve` the server's 8788 when it gets to it first.
        port = builtins.seq rafiPort 8787;
      };
    })

    (lib.mkIf (cfg.stack == "artifact") (
      let
        installation = "${state}/installation";
        key = "${state}/restate-identity.pem";
        openssl = lib.getExe pkgs.openssl;
        worker = name: {
          directory = lib.removePrefix "${root}/" installation;
          config = "wrangler.${name}.toml";
          persistTo = "${state}/wrangler/state";
        };
      in
      {
        # The release engine accepts only signed requests, including discovery.
        services.restate.settings.worker.invoker.request-identity-private-key-pem-file = key;
        services.restate.deployments.engine = {
          uri = "${config.wrangler.dev.engine.url}/restate";
          http1 = true;
          after = [ "devenv:processes:wrangler-engine" ];
        };

        # Unpack like an installation. Wrangler needs a writable project, and the
        # local signing key belongs to this profile, outside the build and archive.
        tasks."rafi:install-artifact" = {
          before = [
            "devenv:processes:restate"
            "devenv:wrangler:migrate-app"
          ];
          exec = ''
            set -euo pipefail
            ${requireClerkKeys}
            mkdir -p "${installation}"
            cd "${installation}"
            if [ ! -s "${key}" ]; then
              ${openssl} genpkey -algorithm ed25519 -out "${key}"
            fi
            public=$(${openssl} pkey -in "${key}" -pubout -outform DER | tail -c 32 | ${lib.getExe pkgs.python3Packages.base58})
            fixture="${root}/testdata/cloudflare-installation"
            cp "$fixture"/wrangler.{app,live}.toml .
            sed "s/^RESTATE_IDENTITY_KEYS = .*/RESTATE_IDENTITY_KEYS = \"publickeyv1_$public\"/" \
              "$fixture/wrangler.engine.toml" > wrangler.engine.toml
            rm -rf worker
            mkdir worker
            tar -xzf ${config.outputs.cloudflare}/worker.tar.gz -C worker
            cp -R "${legalFixtures}" worker/app/assets/legal
          '';
        };

        wrangler.dev = {
          live = worker "live";
          engine = worker "engine";
          app = worker "app" // {
            d1.migrate = [ "DB" ];
          };
        };

        # Wrangler reads [secrets].required from the process environment.
        processes.wrangler-app = {
          ready.exec = ''curl -fsS "${config.wrangler.dev.app.url}/healthz" | grep -Fxq "ok ${cfg.version}"'';
          env = {
            RAFI_PUBLIC_URL = config.wrangler.dev.app.url;
            RESTATE_INGRESS_URL = restateIngressUrl;
            RESTATE_AUTH_TOKEN = "local-restate";
            RAFI_POW_KEY = "local-development-only-local-development-only";
            RAFI_OPERATOR_NAME = "Local development";
            RAFI_OPERATOR_EMAIL = "privacy@example.invalid";
          }
          # The release has no dev auth. Stand-ins let the public pages load;
          # add --profile clerk to sign in with a development instance.
          // lib.optionalAttrs (!cfg.clerk) {
            CLERK_SECRET_KEY = "sk_test_workerscheck";
            CLERK_PUBLISHABLE_KEY = "pk_test_cmFmaS10ZXN0LmNsZXJrLmFjY291bnRzLmRldiQ";
          };
        };
      }
    ))

    (lib.mkIf (cfg.stack == "workers") {
      # The Worker under `wrangler dev --env dev`, its local data (D1, Durable
      # Objects) kept across restarts, the D1 migrations applied before it starts.
      wrangler.dev.app = {
        directory = "apps/worker";
        environment = "dev";
        d1.migrate = [ "DB" ];
        # Ready once the app answers, not when wrangler listens.
        ready.path = "/healthz";
        vars = {
          RAFI_PUBLIC_URL = config.wrangler.dev.app.url;
          RESTATE_INGRESS_URL = restateIngressUrl;
        }
        # The dev environment's RAFI_DEV_AUTH off: Clerk signs in.
        // lib.optionalAttrs cfg.clerk { RAFI_DEV_AUTH = "0"; };
        # The secret key from .env.
        extraArgs = lib.optionals cfg.clerk [
          "--env-file"
          "${root}/.env"
        ];
      };

      # The raffle engine is the same Worker, under /restate.
      services.restate.deployments.engine = {
        uri = "${config.wrangler.dev.app.url}/restate";
        http1 = true;
        after = [ "devenv:processes:wrangler-app" ];
      };

      tasks = {
        # The web app bundle and the participant build ->
        # apps/worker/worker-assets (`just assets` there), then the fixture
        # legal documents into its legal/ (`just assets` copies none: an
        # installation's deploy brings its own).
        "rafi:app-assets" = {
          exec = ''
            just apps/worker/ assets
            cp -R ${legalFixtures} ${appAssets}/legal
            mkdir -p "$(dirname ${appAssetsStamp})"
            touch ${appAssetsStamp}
          '';
          status = ''
            [ -f ${appAssetsStamp} ] \
              && [ -f ${appAssets}/_headers ] \
              && [ -d ${appAssets}/legal ] \
              && [ -f ${webShell} ] \
              && [ -z "$(find ${appAssets}/_headers ${lib.concatStringsSep " " appAssetsSources} \
                -newer ${appAssetsStamp} ! -path apps/web/assets/tailwind.css -print -quit)" ]
          '';
          cwd = root;
          before = [ "devenv:processes:wrangler-app" ];
        };
      }
      // lib.optionalAttrs cfg.clerk {
        # With the clerk profile, the keys are checked every time, so `devenv
        # up` fails before wrangler starts a Worker that would refuse everything.
        "rafi:clerk-keys" = {
          exec = requireClerkKeys;
          before = [ "devenv:processes:wrangler-app" ];
        };
      };
    })
  ];
}
