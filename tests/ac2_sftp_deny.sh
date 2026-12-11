#!/bin/bash
# AC2: ops_readonly must not be able to upload a file. The simulated bastion
# forces opsreadonly into a read-only internal-sftp session; scp uploads use the
# same subsystem, so a denied upload is a real protocol-level denial.
set -u
. "$(cd "$(dirname "$0")" && pwd)/sim/lib.sh"

MODE="${NEGATIVE:-0}"
NAME=bastion-ac2
BASTION_PORT=60022
READONLY=1
[ "$MODE" = "1" ] && READONLY=0

ensure_image
rm_container "$NAME"
docker run -d --name "$NAME" --cap-add=NET_ADMIN -e FIREWALL_MODE=open -e MFA_ENABLED=0 \
  -e AUDIT_ENABLED=0 -e SFTP_READONLY="$READONLY" "$SIM_IMAGE" >/dev/null
wait_sshd "$NAME" || { echo "ABORT: bastion not ready"; exit 2; }
IP=$(container_ip "$NAME")
docker exec "$NAME" bash -c "printf \"demo-payload\" > /tmp/ac2_payload.txt"

echo "--- ops_readonly upload (expect denial) ---"
OUT_RO=$(docker exec "$NAME" sshpass -p readonly-demo-pass scp -P "$BASTION_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null /tmp/ac2_payload.txt "opsreadonly@${IP}:/tmp/ac2_readonly.txt" 2>&1)
RC_RO=$?
echo "$OUT_RO"
echo "EXIT=$RC_RO"

echo "--- ops_admin upload (control, expect success) ---"
OUT_AD=$(docker exec "$NAME" sshpass -p admin-demo-pass scp -P "$BASTION_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null /tmp/ac2_payload.txt "opsadmin@${IP}:/tmp/ac2_admin.txt" 2>&1)
RC_AD=$?
echo "$OUT_AD"
echo "EXIT=$RC_AD"

echo "--- uploaded files inside the simulated bastion ---"
docker exec "$NAME" bash -c "ls -l /tmp/ac2_readonly.txt /tmp/ac2_admin.txt 2>&1"

if [ "$MODE" = "1" ]; then
  echo ""
  if [ "$RC_RO" -eq 0 ]; then
    echo "NEGATIVE CONTROL OK: with a writable sftp subsystem ops_readonly uploads successfully, so the deny assertion turns red"
    exit 0
  fi
  echo "NEGATIVE CONTROL BROKEN: upload still denied with the read-only flag off"
  exit 1
fi

[ "$RC_RO" -ne 0 ] && pass "ops_readonly upload rejected (EXIT=$RC_RO)" || fail "ops_readonly upload succeeded"
case "$OUT_RO" in
  *Permission\ denied*|*permission\ denied*) pass "denial message contains Permission denied" ;;
  *) fail "unexpected denial message" ;;
esac
[ "$RC_AD" -eq 0 ] && pass "ops_admin upload accepted (EXIT=0)" || fail "ops_admin upload rejected"
docker exec "$NAME" test -s /tmp/ac2_admin.txt && pass "ops_admin file present on the bastion" || fail "ops_admin file missing"
docker exec "$NAME" test -e /tmp/ac2_readonly.txt && fail "ops_readonly file unexpectedly present" || pass "ops_readonly file absent"
summary