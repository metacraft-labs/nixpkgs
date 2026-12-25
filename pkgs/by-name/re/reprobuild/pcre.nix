# PCRE 8.45 (the original PCRE, "pcre1"), for the Nim compiler fork only.
#
# The fork's `nim` and `nimsuggest` are built with Nim's std/re, which loads
# libpcre.so.1 at run time and has no PCRE2 port. nixpkgs removed `pcre` on
# 2026-10-25 because upstream ended with 8.45 in 2021, so the package carries
# its own copy. The same copy is used on every channel, so a release behaves
# alike on all of them. It is private to this package: nothing else in the
# package set sees it.
#
# Drop this file when the fork no longer uses std/re.
{
  lib,
  stdenv,
  fetchurl,
  updateAutotoolsGnuConfigScriptsHook,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "reprobuild-pcre";
  version = "8.45";

  src = fetchurl {
    url = "mirror://sourceforge/project/pcre/pcre/${finalAttrs.version}/pcre-${finalAttrs.version}.tar.bz2";
    hash = "sha256-Ta5v3NK7C7bDe1+Xwzwr6VTadDmFNpzdrDVG4yGL/7g=";
  };

  # https://bugs.exim.org/show_bug.cgi?id=2173 (as in nixpkgs' former package)
  patches = [ ./pcre-stacksize-detection.patch ];

  nativeBuildInputs = [ updateAutotoolsGnuConfigScriptsHook ];

  # No JIT: std/re works without it, and an unmaintained library should not be
  # the one asking for writable, executable memory.
  configureFlags = [
    "--enable-unicode-properties"
    "--disable-cpp"
    "--disable-jit"
    "--disable-static"
  ];

  enableParallelBuilding = true;

  preCheck = "patchShebangs RunGrepTest";
  doCheck = stdenv.buildPlatform.canExecute stdenv.hostPlatform;

  meta = {
    description = "Library for Perl Compatible Regular Expressions, version 1";
    homepage = "https://www.pcre.org/";
    license = lib.licenses.bsd3;
    platforms = lib.platforms.unix;
  };
})
