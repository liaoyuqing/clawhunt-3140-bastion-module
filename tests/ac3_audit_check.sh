#!/bin/bash
# AC3: after one operations session the audit list shows the command records and
# the session recording. The simulated bastion records interactive sessions with
# script(1) and appends every command to an audit file.
set -u
. "$(cd "$(dirname "$0")" && pwd)/sim/lib.sh"

MODE="${NEGATIVE:-0}"
NAME=bastion-ac3
BASTION_PORT=60022
AUDIT=1
[ "$MODE" = "1" ] && AUDIT=0

ensure_image
rm_container "$NAME"
docker run -d --name "$NAME" --cap-add=NET_ADMIN -e FIREWALL_MODE=open -e MFA_ENABLED=0 \
  -e AUDIT_ENABLED="$AUDIT" -e SFTP_READONLY=1 "$SIM_IMAGE" >/dev/null
wait_sshd "$NAME" || { echo "ABORT: bastion not ready"; exit 2; }
IP=$(container_ip "$NAME")

echo "--- one operations session with three commands ---"
OUT_SESSION=$(docker exec "$NAME" bash -c "printf 'id\nwhoami\npwd\nexit\n' | sshpass -p admin-demo-pass ssh -p $BASTION_PORT -tt -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=password -o PubkeyAuthentication=no opsadmin@$IP" 2>&1)
RC_SESSION=$?
echo "$OUT_SESSION" | tail -12
echo "SESSION_EXIT=$RC_SESSION"

echo "--- audit list ---"
OUT_AUDIT=$(docker exec "$NAME" auditctl 2>&1)
RC_AUDIT=$?
echo "$OUT_AUDIT"
echo "AUDIT_EXIT=$RC_AUDIT"

if [ "$MODE" = "1" ]; then
  echo ""
  if echo "$OUT_AUDIT" | grep -q "NO_SESSIONS"; then
    echo "NEGATIVE CONTROL OK: with AUDIT_ENABLED=0 the audit list is empty, so the command-count assertion turns red"
    exit 0
  fi
  echo "NEGATIVE CONTROL BROKEN: audit records still exist with auditing disabled"
  exit 1
fi

RECORD_LINE=$(echo "$OUT_AUDIT" | grep "COMMANDS=" | tail -1)
COMMANDS=$(echo "$RECORD_LINE" | sed -n "s/.*COMMANDS=\([0-9]*\).*/\1/p")
BYTES=$(echo "$RECORD_LINE" | sed -n "s/.*BYTES=\([0-9]*\).*/\1/p")
SID=$(echo "$RECORD_LINE" | sed -n "s/.*SESSION=\([^ ]*\).*/\1/p")
RECFILE=$(echo "$RECORD_LINE" | sed -n "s/.*RECORDING=\([^ ]*\).*/\1/p")

[ "$COMMANDS" = "3" ] && pass "audit list reports COMMANDS=3" || fail "unexpected command count: ${COMMANDS:-none}"
[ -n "${BYTES:-}" ] && [ "$BYTES" -gt 0 ] && pass "session recording present (BYTES=$BYTES)" || fail "session recording missing or empty"
if [ -n "${RECFILE:-}" ] && docker exec "$NAME" bash -c "grep -q whoami '$RECFILE'"; then
  pass "recording contains the executed commands"
else
  fail "recording does not contain the executed commands"
fi
[ -n "${SID:-}" ] && pass "audit session id recorded: $SID" || fail "no audit session id"
summary