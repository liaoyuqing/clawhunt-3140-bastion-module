#!/usr/bin/env python3
"""Exercise the exact dry-run path the terraform_data provisioners use.

Takes the policy/audit specs out of the plan, sets BASTION_SPEC_JSON exactly
like local-exec does and runs modules/bastion_controls/apply_controls.py with
--mode dry-run. Nothing touches the network; the rendered request bodies land
in .bastion-controls/ (git-ignored) and prove the provisioner command line is
valid on a plain Python 3 install.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "modules" / "bastion_controls" / "apply_controls.py"


def spec_of(plan, suffix):
    for rc in plan.get("resource_changes", []):
        addr = rc["address"]
        if addr.startswith("module.bastion_controls.") and addr.endswith(suffix):
            return (rc.get("change") or {}).get("after", {}).get("input")
    return None


def run(kind, spec, out_dir):
    env = dict(os.environ)
    env["BASTION_SPEC_JSON"] = json.dumps(spec, sort_keys=True)
    cmd = [sys.executable, str(SCRIPT), "--kind", kind,
           "--instance-id", "bastionhost-example-0001",
           "--region", "cn-hangzhou", "--mode", "dry-run",
           "--out-dir", str(out_dir)]
    print("$ python modules/bastion_controls/apply_controls.py --kind %s --mode dry-run" % kind)
    proc = subprocess.run(cmd, env=env, cwd=str(ROOT), text=True, capture_output=True)
    # Keep machine-specific absolute paths out of the committed evidence.
    out = proc.stdout.replace(str(out_dir), ".bastion-controls").replace(str(ROOT) + os.sep, "")
    err = proc.stderr.replace(str(out_dir), ".bastion-controls").replace(str(ROOT) + os.sep, "")
    sys.stdout.write(out)
    sys.stderr.write(err)
    print("CHILD_EXIT=%d" % proc.returncode)
    return proc.returncode


def main():
    parser = argparse.ArgumentParser(description="Dry-run the control renderer on the planned specs")
    parser.add_argument("--plan", default=str(ROOT / "envs" / "dev" / "plan.json"))
    args = parser.parse_args()
    plan = json.loads(Path(args.plan).read_text(encoding="utf-8"))
    out_dir = ROOT / ".bastion-controls"
    for kind, suffix in [("policy", "terraform_data.bastion_policy_spec"),
                         ("audit", "terraform_data.bastion_audit_spec")]:
        spec = spec_of(plan, suffix)
        if not isinstance(spec, dict):
            print("FAIL missing spec for %s" % kind)
            return 1
        rc = run(kind, spec, out_dir)
        if rc != 0:
            return rc
    for kind in ("policy", "audit"):
        path = out_dir / ("%s-requests.json" % kind)
        print("RENDERED_FILE %s exists=%s" % (path.name, path.is_file()))
        if not path.is_file():
            return 1
    print("DRY-RUN PATH OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
