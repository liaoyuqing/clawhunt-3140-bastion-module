#!/bin/bash
# AC4: a user who has not completed two-factor authentication cannot log in.
# The simulated bastion runs PAM with pam_google_authenticator (TOTP); the
# expect driver completes or omits the verification code for real.
set -u
. "$(cd "$(dirname "$0")" && pwd)/sim/lib.sh"

MODE="${NEGATIVE:-0}"
NAME=bastion-ac4
BASTION_PORT=60022
MFA=1
[ "$MODE" = "1" ] && MFA=0

ensure_image
rm_container "$NAME"
docker run -d --name "$NAME" --hostname bastion --cap-add=NET_ADMIN -e FIREWALL_MODE=open -e MFA_ENABLED="$MFA" \
  -e AUDIT_ENABLED=0 -e SFTP_READONLY=1 "$SIM_IMAGE" >/dev/null
wait_sshd "$NAME" || { echo "ABORT: bastion not ready"; exit 2; }

if [ "$MODE" = "1" ]; then
  echo "--- MFA disabled: password-only login of the user without a token ---"
  OUT=$(docker exec "$NAME" sshpass -p nomfa-demo-pass ssh -p "$BASTION_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=password -o PubkeyAuthentication=no "opsnomfa@bastion" "echo LOGIN_OK" 2>&1)
  RC=$?
  echo "$OUT"
  echo "EXIT=$RC"
  echo ""
  if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q LOGIN_OK; then
    echo "NEGATIVE CONTROL OK: with MFA_ENABLED=0 the user without a token logs in, so the deny assertion turns red"
    exit 0
  fi
  echo "NEGATIVE CONTROL BROKEN: login still denied with MFA disabled"
  exit 1
fi

SECRET=$(docker exec "$NAME" head -1 /home/opsadmin/.google_authenticator | tr -d "\r\n")
OTP=$(docker exec "$NAME" python3 /usr/local/bin/totp.py "$SECRET" | tr -d "\r\n")

echo "--- correct TOTP code: completed 2FA login must succeed ---"
OUT_OK=$(docker exec -e TARGET_USER=opsadmin -e TARGET_PASS=admin-demo-pass -e TARGET_OTP="$OTP" -e TARGET_HOST=bastion "$NAME" expect -f /usr/local/bin/expect_login.exp 2>&1)
RC_OK=$?
echo "$OUT_OK" | tail -3
echo "EXIT=$RC_OK"

echo "--- wrong TOTP code: login must be denied ---"
OUT_BAD=$(docker exec -e TARGET_USER=opsadmin -e TARGET_PASS=admin-demo-pass -e TARGET_OTP=000000 -e TARGET_HOST=bastion "$NAME" expect -f /usr/local/bin/expect_login.exp 2>&1)
RC_BAD=$?
echo "$OUT_BAD" | tail -3
echo "EXIT=$RC_BAD"

echo "--- user without an enrolled token: login must be denied ---"
OUT_NOMFA=$(docker exec -e TARGET_USER=opsnomfa -e TARGET_PASS=nomfa-demo-pass -e TARGET_OTP="$OTP" -e TARGET_HOST=bastion "$NAME" expect -f /usr/local/bin/expect_login.exp 2>&1)
RC_NOMFA=$?
echo "$OUT_NOMFA" | tail -3
echo "EXIT=$RC_NOMFA"

echo ""
if [ "$RC_OK" -eq 0 ] && echo "$OUT_OK" | grep -q RESULT=LOGIN_OK; then
  pass "completed TOTP login succeeds (control)"
else
  fail "completed TOTP login failed"
fi
if [ "$RC_BAD" -ne 0 ] && echo "$OUT_BAD" | grep -q RESULT=DENIED; then
  pass "wrong TOTP code denied (EXIT=$RC_BAD)"
else
  fail "wrong TOTP code was not denied"
fi
if [ "$RC_NOMFA" -ne 0 ] && echo "$OUT_NOMFA" | grep -q RESULT=DENIED; then
  pass "user without enrolled 2FA denied (EXIT=$RC_NOMFA)"
else
  fail "user without enrolled 2FA was not denied"
fi
summary