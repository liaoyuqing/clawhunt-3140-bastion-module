#!/bin/bash
# AC1: from outside admin_cidrs the bastion port must time out or be refused.
# Evidence chain 2 (local behavior simulation): the bastion container runs a
# real iptables ingress rule that only admits the admin CIDR.
set -u
. "$(cd "$(dirname "$0")" && pwd)/sim/lib.sh"

MODE="${NEGATIVE:-0}"
ADMIN_CIDR=192.0.2.0/24
EXT_CIDR=198.51.100.0/24
ADMIN_NET=bastion-sim-admin
EXT_NET=bastion-sim-ext
NAME=bastion-ac1
BASTION_PORT=60022
FIREWALL=enforce
[ "$MODE" = "1" ] && FIREWALL=open

ensure_image
rm_container "$NAME"
rm_network "$ADMIN_NET"
rm_network "$EXT_NET"
docker network create --subnet "$ADMIN_CIDR" "$ADMIN_NET" >/dev/null
docker network create --subnet "$EXT_CIDR" "$EXT_NET" >/dev/null
# The bastion answers to the name "bastion" (container hostname + Docker DNS on
# the user-defined networks), so command output carries no host addresses.
docker run -d --name "$NAME" --hostname bastion --cap-add=NET_ADMIN --network "$ADMIN_NET" \
  -e ADMIN_CIDR="$ADMIN_CIDR" -e FIREWALL_MODE="$FIREWALL" -e MFA_ENABLED=0 \
  -e AUDIT_ENABLED=0 -e SFTP_READONLY=1 "$SIM_IMAGE" >/dev/null
docker network connect "$EXT_NET" "$NAME"
wait_sshd "$NAME" || { echo "ABORT: bastion not ready"; exit 2; }

echo "--- iptables ingress on the simulated bastion ---"
docker exec "$NAME" iptables -S INPUT

echo "--- external client (outside admin_cidrs) -> bastion:${BASTION_PORT} ---"
OUT_EXT=$(docker run --rm --network "$EXT_NET" --entrypoint nc "$SIM_IMAGE" -w 3 -vz bastion "$BASTION_PORT" 2>&1)
RC_EXT=$?
echo "$OUT_EXT" | hide_addr
echo "EXIT=$RC_EXT"

echo "--- admin client (inside admin_cidrs) -> bastion:${BASTION_PORT} ---"
OUT_ADMIN=$(docker run --rm --network "$ADMIN_NET" --entrypoint nc "$SIM_IMAGE" -w 3 -vz bastion "$BASTION_PORT" 2>&1)
RC_ADMIN=$?
echo "$OUT_ADMIN" | hide_addr
echo "EXIT=$RC_ADMIN"

if [ "$MODE" = "1" ]; then
  echo ""
  if [ "$RC_EXT" -eq 0 ]; then
    echo "NEGATIVE CONTROL OK: with FIREWALL_MODE=open the external client connects, so the deny assertion turns red"
    exit 0
  fi
  echo "NEGATIVE CONTROL BROKEN: external client still blocked with the firewall open"
  exit 1
fi

[ "$RC_EXT" -ne 0 ] && pass "external client denied (EXIT=$RC_EXT)" || fail "external client connected from outside admin_cidrs"
case "$OUT_EXT" in
  *timed\ out*|*refused*|*unreachable*) pass "external client saw timeout/refused" ;;
  *) fail "unexpected external client output: $OUT_EXT" ;;
esac
[ "$RC_ADMIN" -eq 0 ] && pass "admin client allowed (EXIT=0)" || fail "admin client blocked"
summary