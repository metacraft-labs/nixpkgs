# `runquota` and `runquotad`, built from the RunQuota revision the packaged
# Reprobuild release pins.
#
# Reprobuild links RunQuota's client library and starts this daemon, so both
# must come from one revision. The `runquota` package next door is a separately
# released version and is therefore not used here. This mirrors
# `packages.default` of RunQuota's own flake.nix; its two extra sources come
# from that revision's flake.lock (./update.sh, "runquotaSources").
{
  lib,
  stdenv,
  bash,
  coreutils,
  just,
  nim,
  sqlite,
  runquotaSrc,
  runquotaRev,
  shmLeaseSrc,
  packageCatalogSrc,
}:

stdenv.mkDerivation {
  pname = "reprobuild-runquota-tools";
  version = "0-unstable-${lib.substring 0 12 runquotaRev}";
  src = runquotaSrc;

  strictDeps = true;
  dontConfigure = true;

  env = {
    REPROBUILD_PACKAGES_ROOT = "${packageCatalogSrc}";
    SHM_LEASE_SRC = "${shmLeaseSrc}/src";
    # The daemon loads SQLite with dlopen; recording the path makes it find
    # nixpkgs' library and keeps that library in the closure.
    RUNQUOTA_SQLITE_LIBRARY = "${sqlite.out}/lib/libsqlite3${stdenv.hostPlatform.extensions.sharedLibrary}";
  };

  nativeBuildInputs = [
    bash
    coreutils
    just
    nim
  ];

  buildPhase = ''
    runHook preBuild
    bash scripts/build_apps.sh
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 -t "$out/bin" build/bin/runquota build/bin/runquotad
    runHook postInstall
  '';

  meta = {
    description = "Local resource lease coordinator, as used by Reprobuild";
    homepage = "https://github.com/metacraft-labs/runquota";
    license = lib.licenses.mit;
    mainProgram = "runquota";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
