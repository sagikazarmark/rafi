{
  buildFrontend,
  importNpmLock,
  nodejs,
}:

let
  nodeModules = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    inherit nodejs;
  };
in
buildFrontend ./. {
  nativeBuildInputs = [ nodejs ];
  preBuild = ''
    ln -s ${nodeModules}/node_modules apps/web/node_modules
    export PATH="${nodeModules}/node_modules/.bin:$PATH"
  '';
}
