#!/bin/bash
# Regenerate every file under evidence/ in one run.
#
# Usage:
#   PATH=/path/to/terraform:$PATH bash tests/gen-evidence.sh [--skip-ac]
#
# --skip-ac regenerates only the terraform/plan/control evidence and leaves the
# Docker-based AC logs and their rendered images untouched.
#
# Each output file starts with the command line that produced it and ends with
# the real exit code, so the log can be checked against the assertion lines.
# Evidence chain 1 (terraform fmt/init/validate/plan + structured asserts) needs
# only terraform and python; evidence chain 2 (AC1-AC4) needs Docker.
SKIP_AC=0
for arg in "$@"; do
  [ "$arg" = "--skip-ac" ] && SKIP_AC=1
done
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
EV="$ROOT/evidence"
TF_BIN="${TF_BIN:-terraform}"
PYTHON="${PYTHON:-python3}"
mkdir -p "$EV"

# cap <evidence-file> <workdir> <command...>
# Writes "$ command", the real stdout/stderr and "EXIT=<code>" into the file.
cap() {
  local out="$1" dir="$2" rc
  shift 2
  {
    printf '$ %s\n' "$*"
    ( cd "$dir" && "$@" 2>&1 )
    rc=$?
    printf 'EXIT=%s\n' "$rc"
  } > "$out" 2>&1
  printf '%s EXIT=%s\n' "$(basename "$out")" "$rc"
  return "$rc"
}

echo '== terraform fmt / init / validate / plan =='
# fmt runs from the repository root so every module and fixture is covered,
# not just the envs/dev subtree.
cap "$EV/terraform-fmt.txt" "$ROOT" "$TF_BIN" fmt -check -recursive
cap "$EV/terraform-version.txt" "$ROOT" "$TF_BIN" version
cap "$EV/terraform-init.txt" "$ROOT/envs/dev" "$TF_BIN" init -input=false -no-color
cap "$EV/terraform-providers.txt" "$ROOT/envs/dev" "$TF_BIN" providers
cap "$EV/terraform-validate.txt" "$ROOT/envs/dev" "$TF_BIN" validate -no-color
cap "$EV/terraform-plan.txt" "$ROOT/envs/dev" "$TF_BIN" plan -input=false -no-color -out=tfplan

echo '== structured plan asserts =='
{
  printf '$ terraform version\n'
  ( cd "$ROOT/envs/dev" && "$TF_BIN" version | head -1 )
  printf '$ grep -m1 version envs/dev/.terraform.lock.hcl\n'
  ( cd "$ROOT" && grep -m1 version envs/dev/.terraform.lock.hcl )
  printf '$ terraform show -json tfplan > plan.json\n'
  ( cd "$ROOT/envs/dev" && "$TF_BIN" show -json tfplan > plan.json )
  printf 'EXIT=%s\n' "$?"
  printf '$ %s tests/plan_assert.py --plan envs/dev/plan.json\n' "$PYTHON"
  ( cd "$ROOT" && "$PYTHON" tests/plan_assert.py --plan envs/dev/plan.json )
  printf 'EXIT=%s\n' "$?"
} > "$EV/plan-assert.txt" 2>&1
tail -1 "$EV/plan-assert.txt"

echo '== plan excerpt (module outputs) =='
( cd "$ROOT" && "$PYTHON" -c "import json; p=json.load(open('envs/dev/plan.json',encoding='utf-8')); json.dump({'outputs': p['planned_values']['outputs']}, open('evidence/plan-excerpt.json','w',encoding='utf-8'), indent=2, sort_keys=True); open('evidence/plan-excerpt.json','a',encoding='utf-8').write(chr(10))" ) && echo 'plan-excerpt.json written'

echo '== negative fixtures: assertions must turn red =='
{
  printf '$ terraform plan  (tests/negative)\n'
  ( cd "$ROOT/tests/negative" && "$TF_BIN" init -input=false -no-color >/dev/null && "$TF_BIN" plan -input=false -no-color -out=tfplan >/dev/null && "$TF_BIN" show -json tfplan > plan.json )
  printf 'EXIT=%s\n' "$?"
  printf '$ %s tests/plan_assert.py --plan tests/negative/plan.json\n' "$PYTHON"
  ( cd "$ROOT" && "$PYTHON" tests/plan_assert.py --plan tests/negative/plan.json )
  rc=$?
  printf 'EXIT=%s\n' "$rc"
  if [ "$rc" -eq 0 ]; then echo 'ERROR: plan_assert passed on the negative fixture'; fi
} > "$EV/plan-assert-negative.txt" 2>&1
grep -c '^FAIL' "$EV/plan-assert-negative.txt" | sed 's/^/negative fixture FAIL lines: /'

echo '== negative fixture: wildcard admin_cidrs =='
{
  printf '$ terraform plan  (tests/negative_cidr)\n'
  ( cd "$ROOT/tests/negative_cidr" && "$TF_BIN" init -input=false -no-color >/dev/null && "$TF_BIN" plan -input=false -no-color )
  printf 'EXIT=%s\n' "$?"
} > "$EV/negative-cidr.txt" 2>&1
tail -3 "$EV/negative-cidr.txt"

echo '== control request bodies (offline render + field asserts) =='
cap "$EV/control-payloads.txt" "$ROOT" "$PYTHON" tests/assert_control_payloads.py --plan envs/dev/plan.json
{
  printf '$ %s tests/render_dry_run.py --plan envs/dev/plan.json\n' "$PYTHON"
  ( cd "$ROOT" && "$PYTHON" tests/render_dry_run.py --plan envs/dev/plan.json )
  printf 'EXIT=%s\n' "$?"
} > "$EV/control-render.txt" 2>&1
tail -1 "$EV/control-render.txt"

echo '== AC1-AC4 behavior simulation =='
if [ "$SKIP_AC" -eq 0 ]; then

cap "$EV/ac1_sg_deny.txt" "$ROOT" bash tests/ac1_sg_deny.sh
cap "$EV/ac2_sftp_deny.txt" "$ROOT" bash tests/ac2_sftp_deny.sh
cap "$EV/ac3_audit_check.txt" "$ROOT" bash tests/ac3_audit_check.sh
cap "$EV/ac4_mfa_deny.txt" "$ROOT" bash tests/ac4_mfa_deny.sh

echo '== negative controls: each check must turn red =='
cap "$EV/ac1-negative-control.txt" "$ROOT" env NEGATIVE=1 bash tests/ac1_sg_deny.sh
cap "$EV/ac2-negative-control.txt" "$ROOT" env NEGATIVE=1 bash tests/ac2_sftp_deny.sh
cap "$EV/ac3-negative-control.txt" "$ROOT" env NEGATIVE=1 bash tests/ac3_audit_check.sh
cap "$EV/ac4-negative-control.txt" "$ROOT" env NEGATIVE=1 bash tests/ac4_mfa_deny.sh

fi

echo '== AC state log =='
"$PYTHON" "$ROOT/tests/ac_states.py"

echo ''
echo 'evidence regenerated in $EV'