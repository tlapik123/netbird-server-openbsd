#!/bin/sh
# Cross-builds the NetBird combined server (management + signal + relay + STUN)
# for OpenBSD amd64 from Linux, with cgo, from unpatched upstream source.
#
# Usage: ./build.sh            -> out/netbird-server-openbsd-amd64
# Needs on PATH: go, clang, ld.lld, curl, tar, sha256sum.
# Worked on 2026-12-01 with go 1.27.4 and clang/lld 23.1.5.
# Everything is written inside this directory.
#
# Versions and checksums are pinned in versions.sh.
set -eu

B=$(cd "$(dirname "$0")" && pwd)
. "$B/versions.sh"
V=$(echo "$OBSD" | tr -d .)
mkdir -p "$B/sets" "$B/src" "$B/out" "$B/.go"

fetch() { # url file sha256
  [ -f "$2" ] || curl -sSL -o "$2" "$1"
  echo "$3  $2" | sha256sum -c -
}
fetch "https://github.com/netbirdio/netbird/archive/refs/tags/v$TAG.tar.gz" "$B/sets/netbird-$TAG.tar.gz" "$SRC_SHA256"
fetch "https://cdn.openbsd.org/pub/OpenBSD/$OBSD/amd64/base$V.tgz" "$B/sets/base$V.tgz" "$BASE_SHA256"
fetch "https://cdn.openbsd.org/pub/OpenBSD/$OBSD/amd64/comp$V.tgz" "$B/sets/comp$V.tgz" "$COMP_SHA256"

[ -d "$B/src/netbird-$TAG" ] || tar xzf "$B/sets/netbird-$TAG.tar.gz" -C "$B/src"

# Sysroot: OpenBSD headers and libraries only.
S="$B/sysroot-$OBSD"
if [ ! -f "$S/usr/lib/libc.so" ]; then
  mkdir -p "$S"
  tar xzf "$B/sets/base$V.tgz" -C "$S" ./usr/lib ./usr/libdata
  tar xzf "$B/sets/comp$V.tgz" -C "$S" ./usr/include ./usr/lib
  # Upstream lld looks for libc.so; OpenBSD ships only libc.so.<major>.<minor>.
  # Without these links it silently links libc.a and the result is not a
  # normal OpenBSD binary.
  for f in "$S"/usr/lib/libc.so.* "$S"/usr/lib/libpthread.so.* "$S"/usr/lib/libm.so.*; do
    ln -sf "$(basename "$f")" "${f%%.so.*}.so"
  done
fi

# Compiler wrapper: Go passes OpenBSD's "-nopie", which upstream lld does not know.
cat > "$B/out/obsd-cc" <<EOF
#!/bin/sh
n=\$#; i=0
while [ \$i -lt \$n ]; do a=\$1; shift; i=\$((i+1))
  [ "\$a" = "-Wl,-nopie" ] && a="-Wl,--no-pie"
  set -- "\$@" "\$a"
done
exec clang --target=x86_64-unknown-openbsd$OBSD --sysroot=$S "\$@"
EOF
chmod +x "$B/out/obsd-cc"

export GOPATH="$B/.go" GOCACHE="$B/.go/cache" GOMODCACHE="$B/.go/mod"
export GOTOOLCHAIN=local GOFLAGS=-modcacherw
export CC="$B/out/obsd-cc" CGO_LDFLAGS=-fuse-ld=lld
cd "$B/src/netbird-$TAG"
# cgo is required: without it the management store does not compile (go-sqlite3).
CGO_ENABLED=1 GOOS=openbsd GOARCH=amd64 go build -trimpath \
  -ldflags "-X github.com/netbirdio/netbird/version.version=$TAG -extldflags=-fuse-ld=lld" \
  -o "$B/out/netbird-server-openbsd-amd64" ./combined

cd "$B/out"
sha256sum netbird-server-openbsd-amd64 | tee netbird-server-openbsd-amd64.sha256
# Must list libc.so.* and libpthread.so.* as NEEDED; none means it linked statically.
readelf -d netbird-server-openbsd-amd64 | grep NEEDED
