#!/bin/bash
# Shared helpers for the bastion behavior simulation (evidence chain 2).
set -u

LIB_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(cd "$LIB_DIR/../.." && pwd)
SIM_IMAGE="${SIM_IMAGE:-bastion-sim:1.0}"
BUILD_MIRROR="${DEBIAN_MIRROR:-mirrors.aliyun.com}"

case "$(uname -s)" in
  CYGWIN*|MINGW*|MSYS*) export MSYS_NO_PATHCONV=1 ;;
esac

host_path() {
  case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*) cygpath -w "$1" ;;
    *) printf "%s" "$1" ;;
  esac
}

# Client tools echo the resolved address of the simulated host next to the name
# (for example "connect to bastion (a.b.c.d) port ..."); collapse it so delivered
# logs and screenshots do not record host addresses. Exit codes and messages are
# untouched.
hide_addr() {
  sed -E 's/(([0-9]{1,3}\.){3}[0-9]{1,3})/<resolved>/g'
}

PASSED=0
FAILED=0
pass() { echo "PASS $*"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $*"; FAILED=$((FAILED + 1)); }
summary() {
  echo ""
  echo "SUMMARY passed=$PASSED failed=$FAILED"
  if [ "$FAILED" -eq 0 ]; then return 0; else return 1; fi
}

ensure_image() {
  if docker image inspect "$SIM_IMAGE" >/dev/null 2>&1; then
    return 0
  fi
  echo "building simulation image $SIM_IMAGE"
  docker build --build-arg "DEBIAN_MIRROR=$BUILD_MIRROR" -t "$SIM_IMAGE" "$(host_path "$LIB_DIR")" || { echo "image build failed"; exit 2; }
}

rm_container() { docker rm -f "$1" >/dev/null 2>&1 || true; }
rm_network() { docker network rm "$1" >/dev/null 2>&1 || true; }

wait_sshd() {
  local name="$1" i
  for i in $(seq 1 40); do
    if docker exec "$name" bash -c "ss -ltn 2>/dev/null | grep -q ":60022""; then
      return 0
    fi
    sleep 0.5
  done
  echo "sshd did not become ready in $name"
  docker logs "$name" 2>&1 | tail -20
  return 1
}

container_ip() {
  docker inspect -f "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}" "$1"
}

run_ssh() {
  local name="$1"; shift
  docker exec "$name" "$@"
}