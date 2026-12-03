#!/bin/sh
# Starts the built server on loopback and checks what patches/admin-allow.patch
# promises: with NB_ADMIN_ALLOW set, peers still get through and everything
# else is refused; without it, nothing is refused.
#
# Usage: test/live.sh <path to the netbird-server binary>
# Needs: curl with HTTP/2, openssl, nc. Writes only under a temporary directory.
# Run by CI on OpenBSD; works on Linux with a Linux build too.
#
# Run it only where nothing else can reach this machine (a CI VM, an empty
# network namespace). The requests go to 127.0.0.1, but the server listens on
# every address whatever its config says: TCP 18443 and 19090 and UDP 13478,
# and in the run without the variable an unprotected fresh server with its
# set-up API, and TCP 33073.
#
# What it shows is how requests are sorted. It enrols no peer and holds no
# connection open, so it does not show that a real client works.
set -eu

BIN=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
T=$(mktemp -d)
PID=
cleanup() { [ -z "$PID" ] || kill "$PID" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT
trap 'exit 1' INT TERM

mkdir "$T/data" "$T/tmp"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost \
  -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
cat > "$T/config.yaml" <<CFG
server:
  listenAddress: ":18443"
  exposedAddress: "https://localhost:18443"
  stunPorts:
    - 13478
  metricsPort: 19090
  healthcheckAddress: "127.0.0.1:19000"
  logLevel: "info"
  logFile: "console"
  tls:
    certFile: "$T/cert.pem"
    keyFile: "$T/key.pem"
  authSecret: "$(openssl rand -hex 32)"
  dataDir: "$T/data"
  disableAnonymousMetrics: true
  disableGeoliteUpdate: true
  auth:
    issuer: "https://localhost:18443/oauth2"
    dashboardRedirectURIs:
      - "https://localhost:18443/nb-auth"
    cliRedirectURIs:
      - "http://localhost:53000/"
  store:
    engine: "sqlite"
CFG

U=https://127.0.0.1:18443
fail=0

# code [curl options...] <path>: the HTTP status, 000 when there is no answer.
code() { curl -sk -m 10 -o /dev/null -w '%{http_code}' "$@" || true; }
# A gRPC call with an empty message: HTTP/2, the gRPC content type, one frame.
grpc() {
  printf '\0\0\0\0\0' | code --http2 -X POST -H 'content-type: application/grpc' \
    -H 'te: trailers' --data-binary @- "$U$1"
}
# The gRPC status of the same call: 0 is success, 12 "no such service or
# method"; empty when the answer was not gRPC at all.
grpcstatus() {
  printf '\0\0\0\0\0' | curl -sk -m 10 -o /dev/null -D - --http2 -X POST \
    -H 'content-type: application/grpc' -H 'te: trailers' --data-binary @- "$U$1" |
    tr -d '\r' | sed -n 's/^grpc-status: //p' | tail -1
}
# check <what> <got> is|not <status>
check() {
  if { [ "$3" = is ] && [ "$2" = "$4" ]; } || { [ "$3" = not ] && [ "$2" != "$4" ] && [ "$2" != 000 ] && [ -n "$2" ]; }; then
    echo "ok    $1: $2"
  else
    echo "FAIL  $1: got $2, want $3 $4"; fail=1
  fi
}

# start_server <log name> [NAME=value]: with no second argument NB_ADMIN_ALLOW is unset.
start_server() {
  log=$T/$1.log
  (
    cd "$T"
    unset NB_ADMIN_ALLOW
    [ $# -lt 2 ] || export "$2"
    export HOME="$T/data" TMPDIR="$T/tmp" NB_DISABLE_GEOLOCATION=true
    exec "$BIN" --config "$T/config.yaml" > "$log" 2>&1
  ) &
  PID=$!
  i=0
  until [ "$(code $U/api/instance)" != 000 ]; do
    i=$((i + 1))
    if [ $i -gt 180 ] || ! kill -0 $PID 2>/dev/null; then
      echo "the server did not come up:"; cat "$log"; exit 1
    fi
    sleep 1
  done
}
stop_server() { kill $PID; wait $PID 2>/dev/null || true; PID=; }

echo "== NB_ADMIN_ALLOW=192.0.2.1: this machine is a stranger"
start_server strict NB_ADMIN_ALLOW=192.0.2.1
grep -q 'NB_ADMIN_ALLOW is set' "$log" || { echo "FAIL  no start-up line about NB_ADMIN_ALLOW"; fail=1; }
check "management gRPC (GetServerKey)" "$(grpc /management.ManagementService/GetServerKey)" is 200
check "management gRPC status" "$(grpcstatus /management.ManagementService/GetServerKey)" is 0
check "signal gRPC" "$(grpc /signalexchange.SignalExchange/Send)" is 200
check "signal gRPC status" "$(grpcstatus /signalexchange.SignalExchange/Send)" is 0
check "OPTIONS *" "$(code --http1.1 -X OPTIONS --request-target '*' $U)" is 403
# 426: the relay's WebSocket handler answered a request that is no WebSocket.
check "relay" "$(code --http1.1 $U/relay)" is 426
check "proxy service gRPC" "$(grpc /management.ProxyService/GetMappingUpdate)" is 403
check "peer path without gRPC, HTTP/1.1" "$(code --http1.1 -X POST $U/management.ManagementService/GetServerKey)" is 403
check "peer path without gRPC, HTTP/2" "$(code --http2 -X POST $U/management.ManagementService/GetServerKey)" is 403
check "login provider" "$(code $U/oauth2/.well-known/openid-configuration)" is 403
check "login provider, double slash" "$(code --path-as-is $U//oauth2/.well-known/openid-configuration)" is 403
check "API" "$(code $U/api/instance)" is 403
check "API, setup" "$(code -X POST $U/api/setup)" is 403
check "WebSocket proxy" "$(code --http1.1 $U/ws-proxy/management)" is 403
check "relay with a trailing slash" "$(code --http1.1 $U/relay/)" is 403
check "root" "$(code $U/)" is 403
if nc -z 127.0.0.1 33073 2>/dev/null; then
  echo "FAIL  the legacy gRPC port 33073 is open"; fail=1
else
  echo "ok    the legacy gRPC port 33073 is closed"
fi
stop_server

echo "== NB_ADMIN_ALLOW=127.0.0.1: this machine is listed"
start_server listed NB_ADMIN_ALLOW=127.0.0.1
check "management gRPC (GetServerKey)" "$(grpc /management.ManagementService/GetServerKey)" is 200
check "login provider" "$(code $U/oauth2/.well-known/openid-configuration)" is 200
check "API" "$(code $U/api/instance)" is 200
check "proxy service gRPC" "$(grpc /management.ProxyService/GetMappingUpdate)" is 200
# 16: the service answered and wants its token; the call carries none.
check "proxy service gRPC status" "$(grpcstatus /management.ProxyService/GetMappingUpdate)" is 16
stop_server

echo "== NB_ADMIN_ALLOW not set: as upstream"
start_server unset
grep -q 'NB_ADMIN_ALLOW is not set' "$log" || { echo "FAIL  no start-up line about NB_ADMIN_ALLOW"; fail=1; }
check "login provider" "$(code $U/oauth2/.well-known/openid-configuration)" is 200
check "API" "$(code $U/api/instance)" is 200
if nc -z 127.0.0.1 33073 2>/dev/null; then
  echo "ok    the legacy gRPC port 33073 is open, as upstream"
else
  echo "FAIL  the legacy gRPC port 33073 is closed without the variable"; fail=1
fi
stop_server

echo "== a broken NB_ADMIN_ALLOW must stop the server"
for v in "" "home" "192.0.2.1,nonsense"; do
  if (cd "$T" && NB_ADMIN_ALLOW=$v HOME=$T/data TMPDIR=$T/tmp NB_DISABLE_GEOLOCATION=true \
      "$BIN" --config "$T/config.yaml" > "$T/bad.log" 2>&1 & p=$!
      i=0; while kill -0 $p 2>/dev/null && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
      if kill -0 $p 2>/dev/null; then kill $p; exit 1; fi; wait $p; [ $? -ne 0 ]) &&
      grep -q 'NB_ADMIN_ALLOW: ' "$T/bad.log"; then
    echo "ok    NB_ADMIN_ALLOW='$v': refused to start"
  else
    echo "FAIL  NB_ADMIN_ALLOW='$v': the server started, exited with 0, or failed for another reason"; fail=1
  fi
done

[ $fail -eq 0 ] && echo "all checks passed"
exit $fail
