{
  pkgs,
  toolchain,
  moonRegistryIndex,
}:
let
  inherit (pkgs) lib;
  moduleLines = lib.splitString "\n" (builtins.readFile ./moon.mod);
  versionLine = lib.findFirst (line: lib.hasPrefix "version = " line) "" moduleLines;
  version = builtins.fromJSON (lib.removePrefix "version = " versionLine);
  initMoonHome = ''
    export HOME="$TMPDIR"
    export MOON_HOME="$TMPDIR/moon-home"
    mkdir -p "$MOON_HOME/registry"
    ln -s ${moonRegistryIndex} "$MOON_HOME/registry/index"
  '';
  mooncakeCache = pkgs.stdenvNoCC.mkDerivation {
    name = "actrun-mooncake-cache";
    src = ./.;
    nativeBuildInputs = [ toolchain pkgs.git ];
    outputHashMode = "recursive";
    outputHash = "sha256-gypyNZbJTdbas/Vpwhl/X7ryVeyNV1u9ezq1wLf7K+k=";
    buildPhase = ''
      ${initMoonHome}
      export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
      moon check --dry-run --target native src/cmd/actrun >/dev/null
    '';
    installPhase = ''
      find "$MOON_HOME/registry/cache" -type f -name '*.zip.lock' -delete
      cp -r "$MOON_HOME/registry/cache" "$out"
    '';
  };
in
pkgs.stdenv.mkDerivation {
  pname = "actrun";
  inherit version;
  src = ./.;
  nativeBuildInputs = [ toolchain pkgs.makeWrapper ];
  buildPhase = ''
    runHook preBuild
    ${initMoonHome}
    cp -r ${mooncakeCache} "$MOON_HOME/registry/cache"
    chmod -R u+w "$MOON_HOME/registry/cache"
    moon build --release --target native src/cmd/actrun
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 _build/native/release/build/mizchi/actrun/cmd/actrun/actrun.exe "$out/bin/actrun"
    wrapProgram "$out/bin/actrun" --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.git ]}
    runHook postInstall
  '';
  meta = {
    description = "Run GitHub Actions locally";
    homepage = "https://github.com/mizchi/actrun";
    mainProgram = "actrun";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "x86_64-darwin"
      "aarch64-darwin"
    ];
  };
}
