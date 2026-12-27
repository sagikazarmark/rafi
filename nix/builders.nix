{
  pkgs,
  lib,
  dioxus,
  workers,
}:
let
  workspace = ../.;
  tools = {
    inherit pkgs;
    lockFile = ../Cargo.lock;
  };
  dx = dioxus.lib.platformFromCargoLock tools;
  cf = workers.lib.platformFromCargoLock tools;

  tracked = lib.fileset.gitTracked workspace;
  trackedSource =
    root: fileset:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.intersection tracked fileset;
    };

  # Editing build definitions alone shouldn't invalidate the Rust sources.
  src = trackedSource workspace (
    lib.fileset.unions [
      ../Cargo.toml
      ../Cargo.lock
      (lib.fileset.fileFilter (file: file.name != "default.nix") ../apps)
      ../crates
      ../testbeds
      ../migrations
    ]
  );
  project =
    builder: root:
    builder.lib.projectArgs {
      inherit root workspace;
      cargoLock.outputHashes."dioxus-primitives-0.0.1" =
        "sha256-xkrKRdeqOqJjMxruNeaKXcJempSx/JkkooxPgvyq5PU=";
    }
    // {
      inherit src;
    };
in
{
  inherit trackedSource;
  inherit (cf) buildWorkerBundle buildWorkerDeployment;

  buildFrontend =
    root: args:
    let
      directory = lib.removePrefix "${toString workspace}/" (toString root);
    in
    dx.buildDioxusBundle (
      project dioxus root
      // {
        fullstack = false;
        # Cloudflare compresses at the edge. Leave precompression to native builds.
        postPatch = ''
          substituteInPlace ${directory}/Dioxus.toml \
            --replace-fail 'pre_compress = true' 'pre_compress = false'
        '';
      }
      // args
    );

  buildWorker = root: args: cf.buildWorker (project workers root // args);

  # Reproducible archive without a leading directory: installations unpack into worker/.
  buildWorkerTarball =
    deployment:
    pkgs.runCommand "worker.tar.gz" { allowedReferences = [ ]; } ''
      tar -C ${deployment} \
        --sort=name --mtime="@$SOURCE_DATE_EPOCH" \
        --owner=0 --group=0 --numeric-owner --mode=u+rwX,go=rX \
        --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
        --use-compress-program="gzip -9 -n" \
        -cf "$out" VERSION app deploy.sh engine live migrations
    '';
}
