# Pins the tools build.sh needs. build.sh itself stays the recipe and works
# without Nix. Usage: devenv shell build   -> out/netbird-server-openbsd-amd64
# To move the pinned versions: devenv update (rewrites devenv.lock).
{ pkgs, ... }:
let
  llvm = pkgs.llvmPackages;
in {
  # The unwrapped clang: nixpkgs' default wrapper adds host include paths and
  # hardening flags meant for Nix packages, not for an OpenBSD sysroot.
  packages = [
    pkgs.go
    llvm.clang-unwrapped
    llvm.lld
    pkgs.binutils-unwrapped # readelf
    pkgs.curl
    pkgs.gnutar
    pkgs.gzip
    pkgs.gnupatch
    pkgs.coreutils
  ];

  scripts.build.exec = ''
    exec "$DEVENV_ROOT/build.sh"
  '';
}
