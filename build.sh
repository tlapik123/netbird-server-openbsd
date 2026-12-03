#!/bin/sh
# Cross-builds the NetBird combined server (management + signal + relay + STUN)
# for OpenBSD amd64 from Linux, with cgo, from upstream source with the patches
# in patches/ applied (see README, "The patch").
#
# Usage: ./build.sh            -> out/netbird-server-openbsd-amd64
# Needs on PATH: go (1.26 or newer), clang, ld.lld, curl, tar, patch, sha256sum, readelf.
# Worked on 2026-12-01 with go 1.27.4 and clang/lld 23.1.5.
# Everything is written inside this directory.
#
# Versions and checksums are pinned in versions.sh.
set -eu

B=$(cd "$(dirname "$0")" && pwd)
. "$B/versions.sh"
V=$(echo "$OBSD" | tr -d .)
mkdir -p "$B/sets" "$B/out" "$B/.go"

fetch() { # url file sha256
  [ -f "$2" ] || { curl -fsSL -o "$2.part" "$1"; mv "$2.part" "$2"; }
  echo "$3  $2" | sha256sum -c - || {
    rm -f "$2"; echo "removed $2 (bad checksum); run again to download it" >&2; exit 1; }
}
fetch "https://github.com/netbirdio/netbird/archive/refs/tags/v$TAG.tar.gz" "$B/sets/netbird-$TAG.tar.gz" "$SRC_SHA256"
fetch "https://cdn.openbsd.org/pub/OpenBSD/$OBSD/amd64/base$V.tgz" "$B/sets/base$V.tgz" "$BASE_SHA256"
fetch "https://cdn.openbsd.org/pub/OpenBSD/$OBSD/amd64/comp$V.tgz" "$B/sets/comp$V.tgz" "$COMP_SHA256"

# Source and sysroot are unpacked fresh every run, so what is compiled is
# always what was just verified. It takes seconds; Go's cache keeps the build fast.
# One run at a time per checkout.
S="$B/sysroot-$OBSD"
rm -rf "$B/src/netbird-$TAG" "$S"
mkdir -p "$B/src" "$S"
tar xzf "$B/sets/netbird-$TAG.tar.gz" -C "$B/src"
# Sysroot: OpenBSD headers and libraries only.
tar xzf "$B/sets/base$V.tgz" -C "$S" ./usr/lib ./usr/libdata
tar xzf "$B/sets/comp$V.tgz" -C "$S" ./usr/include ./usr/lib
# Upstream lld looks for libc.so; OpenBSD ships only libc.so.<major>.<minor>.
# Without these links it silently links libc.a and the result is not a
# normal OpenBSD binary.
for f in "$S"/usr/lib/libc.so.* "$S"/usr/lib/libpthread.so.* "$S"/usr/lib/libm.so.*; do
  ln -sf "$(basename "$f")" "${f%%.so.*}.so"
done

# The patches, in name order. -F0: every context line of a hunk must match or
# the build stops; after a new TAG that is the wanted failure. A hunk may still
# land at another line number when lines were added above it.
for p in "$B"/patches/*.patch; do
  echo "applying ${p##*/}"
  (cd "$B/src/netbird-$TAG" && patch -p1 -F0 < "$p")
done

export GOPATH="$B/.go" GOCACHE="$B/.go/cache" GOMODCACHE="$B/.go/mod"
export GOTOOLCHAIN=local GOFLAGS=-modcacherw
# CC is a bare name found through PATH, so a checkout path with spaces works.
export PATH="$B:$PATH" CC=obsd-cc CGO_LDFLAGS=-fuse-ld=lld
export NB_TARGET="x86_64-unknown-openbsd$OBSD" NB_SYSROOT="$S"
cd "$B/src/netbird-$TAG"
# The patch's own tests, for the machine the build runs on. They need no cgo.
CGO_ENABLED=0 go test ./util/adminallow/
# cgo is required: without it the management store does not compile (go-sqlite3).
# -buildvcs=false: the source is unpacked inside this checkout, and Go would
# otherwise stamp this repository's commit and dirty state into the binary.
CGO_ENABLED=1 GOOS=openbsd GOARCH=amd64 go build -trimpath -buildvcs=false \
  -ldflags "-X github.com/netbirdio/netbird/version.version=$TAG -extldflags=-fuse-ld=lld" \
  -o "$B/out/netbird-server-openbsd-amd64" ./combined

cd "$B/out"
sha256sum netbird-server-openbsd-amd64 | tee netbird-server-openbsd-amd64.sha256
# Both must be NEEDED; if one is missing it was linked statically.
d=$(readelf -d netbird-server-openbsd-amd64 | grep NEEDED)
echo "$d"
for l in libc libpthread; do
  echo "$d" | grep -q "\[$l\.so\." || { echo "$l is not dynamically linked" >&2; exit 1; }
done
