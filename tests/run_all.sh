#!/bin/bash
# Run every check in this repository in order: terraform fmt/init/validate/plan
# plus plan_assert, the two negative fixtures, the four AC behavior simulations
# and their negative controls. Exits non-zero on the first unexpected result.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TF_BIN="${TF_BIN:-terraform}"
PYTHON="${PYTHON:-python3}"

step() { echo ""; echo "=== $* ==="; }

step "terraform fmt -check (repository root, all modules and fixtures)"
( cd "$ROOT" && "$TF_BIN" fmt -check -recursive ) || exit 1

step "terraform init / validate / plan / plan_assert"
( cd "$ROOT/envs/dev" \
  && "$TF_BIN" init -input=false -no-color >/dev/null \
  && "$TF_BIN" validate -no-color \
  && "$TF_BIN" plan -input=false -no-color -out=tfplan >/dev/null \
  && "$TF_BIN" show -json tfplan > plan.json \
  && "$PYTHON" ../../tests/plan_assert.py --plan plan.json ) || exit 1

step "control payloads: rendered request bodies must match the matrix"
( cd "$ROOT" && "$PYTHON" tests/assert_control_payloads.py --plan envs/dev/plan.json ) || exit 1
( cd "$ROOT" && "$PYTHON" tests/render_dry_run.py --plan envs/dev/plan.json ) || exit 1

step "negative fixture: contract knobs must turn assertions red"
( cd "$ROOT/tests/negative" \
  && "$TF_BIN" init -input=false -no-color >/dev/null \
  && "$TF_BIN" plan -input=false -no-color -out=tfplan >/dev/null \
  && "$TF_BIN" show -json tfplan > plan.json ) || exit 1
if ( cd "$ROOT/tests/negative" && "$PYTHON" ../plan_assert.py --plan plan.json >/dev/null ); then
  echo "ERROR: plan_assert passed on the negative fixture"
  exit 1
fi
echo "negative fixture rejected as expected"

step "negative fixture: wildcard admin_cidrs must be rejected by variable validation"
if ( cd "$ROOT/tests/negative_cidr" && "$TF_BIN" init -input=false -no-color >/dev/null && "$TF_BIN" plan -input=false -no-color >/dev/null 2>&1 ); then
  echo "ERROR: wildcard admin_cidrs was accepted"
  exit 1
fi
echo "wildcard admin_cidrs rejected as expected"

step "AC1 sg deny"
bash "$ROOT/tests/ac1_sg_deny.sh" || exit 1
step "AC2 sftp deny"
bash "$ROOT/tests/ac2_sftp_deny.sh" || exit 1
step "AC3 audit"
bash "$ROOT/tests/ac3_audit_check.sh" || exit 1
step "AC4 mfa deny"
bash "$ROOT/tests/ac4_mfa_deny.sh" || exit 1

step "negative controls"
NEGATIVE=1 bash "$ROOT/tests/ac1_sg_deny.sh" || exit 1
NEGATIVE=1 bash "$ROOT/tests/ac2_sftp_deny.sh" || exit 1
NEGATIVE=1 bash "$ROOT/tests/ac3_audit_check.sh" || exit 1
NEGATIVE=1 bash "$ROOT/tests/ac4_mfa_deny.sh" || exit 1

echo ""
echo "ALL CHECKS PASSED"