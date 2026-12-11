#!/usr/bin/env python3
"""Assert the bastion control request bodies rendered for apply time.

Reads the plan JSON, picks the specs that modules/bastion hands to
modules/bastion_controls, runs the same renderer the local-exec provisioner
uses and checks every security-relevant field. No network, no credentials, no
cloud account: rendering is a pure function of the spec.

    python tests/assert_control_payloads.py --plan envs/dev/plan.json
"""
import argparse
import hashlib
import importlib.util
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RENDERER = ROOT / "modules" / "bastion_controls" / "apply_controls.py"


def load_renderer():
    spec = importlib.util.spec_from_file_location("apply_controls", RENDERER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def spec_sha(spec):
    return hashlib.sha256(json.dumps(spec, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


class Checker:
    def __init__(self):
        self.passed = 0
        self.failed = 0

    def check(self, ok, name, detail=""):
        if ok:
            self.passed += 1
            print("PASS %s" % name)
        else:
            self.failed += 1
            print("FAIL %s%s" % (name, (" :: " + str(detail)) if detail else ""))


def main():
    parser = argparse.ArgumentParser(description="Assert rendered bastion control payloads")
    parser.add_argument("--plan", default=str(ROOT / "envs" / "dev" / "plan.json"))
    args = parser.parse_args()

    plan = json.loads(Path(args.plan).read_text(encoding="utf-8"))
    changes = {rc["address"]: rc["change"] for rc in plan.get("resource_changes", [])}

    def spec_of(suffix):
        for addr, change in changes.items():
            if addr.startswith("module.bastion_controls.") and addr.endswith(suffix):
                after = change.get("after") or {}
                return after.get("input"), addr
        return None, None

    policy_spec, policy_addr = spec_of("terraform_data.bastion_policy_spec")
    audit_spec, audit_addr = spec_of("terraform_data.bastion_audit_spec")

    renderer = load_renderer()
    c = Checker()

    c.check(isinstance(policy_spec, dict), "policy spec planned in module.bastion_controls", policy_addr)
    c.check(isinstance(audit_spec, dict), "audit spec planned in module.bastion_controls", audit_addr)
    if not isinstance(policy_spec, dict) or not isinstance(audit_spec, dict):
        print("")
        print("Summary: %d passed, %d failed" % (c.passed, c.failed))
        return 1

    policy = renderer.render_policy(policy_spec, "cn-hangzhou")
    audit = renderer.render_audit(audit_spec, "cn-hangzhou")

    actions = [r["action"] for r in policy["requests"]]
    c.check(actions[0] == "CreatePolicy", "policy request starts with CreatePolicy", actions)
    c.check(actions.count("AddPolicyRule") == len(policy_spec.get("rules") or []),
            "one AddPolicyRule per matrix row", actions)
    c.check(actions[-1] == "ModifyInstanceTwoFactor", "policy payload enforces two-factor", actions)
    c.check(policy["spec_sha256"] == spec_sha(policy_spec), "policy payload pins the spec sha256")
    c.check(sorted(r["operation"] for r in policy["resolution"]) == ["ListHostGroups", "ListUserGroups"],
            "group ids resolved by name at apply time", policy["resolution"])

    rules = {(r["user_group_names"][0], r["host_group_names"][0]): r for r in policy["rules"]}
    ro = rules.get(("ops_readonly", "app_hosts"))
    c.check(ro is not None, "ops_readonly x app_hosts rule rendered", sorted(rules))
    if ro:
        c.check(ro["file_upload"] is False, "ops_readonly file_upload false")
        c.check(ro["file_download"] is False, "ops_readonly file_download false")
        c.check(ro["protocol"] == "SSH" and ro["port_range"] == "22/22", "ops_readonly SSH 22", ro)
    admin_app = rules.get(("ops_admin", "app_hosts"))
    c.check(admin_app is not None and admin_app["protocol"] == "SSH" and admin_app["port_range"] == "22/22",
            "ops_admin SSH 22 to app_hosts", admin_app)
    admin_db = rules.get(("ops_admin", "data_ops"))
    c.check(admin_db is not None and admin_db["protocol"] == "PostgreSQL" and admin_db["port_range"] == "5432/5432",
            "ops_admin PostgreSQL 5432 to data_ops", admin_db)
    c.check(admin_db is not None and admin_db["file_upload"] is False and admin_db["file_download"] is False,
            "database forwarding keeps file transfer off", admin_db)

    rule_params = [r["params"] for r in policy["requests"] if r["action"] == "AddPolicyRule"]
    readonly_params = [p for p in rule_params if p["RuleName"].startswith("ops_readonly-")]
    c.check(len(readonly_params) == 1 and readonly_params[0]["FileUpload"] == "false" and readonly_params[0]["FileDownload"] == "false",
            "CreatePolicy rule for ops_readonly disables file transfer", readonly_params)
    c.check(all(p["UserGroupIds"].startswith("[") for p in rule_params), "group ids sent as JSON arrays")

    mfa = [r for r in policy["requests"] if r["action"] == "ModifyInstanceTwoFactor"][0]
    c.check(mfa["params"]["EnableTwoFactor"] == "true", "ModifyInstanceTwoFactor enables 2FA", mfa["params"])

    c.check(audit["spec_sha256"] == spec_sha(audit_spec), "audit payload pins the spec sha256")
    settings = audit["settings"]
    c.check(settings["command_audit"] is True, "command audit requested")
    c.check(settings["session_recording"] is True, "session recording requested")
    c.check(settings["retention_days"] >= 180, "retention >= 180 days", settings["retention_days"])
    c.check(settings["export_bucket"] == "backups" and settings["export_prefix"] == "audit/",
            "archive targets the backups bucket", settings)
    c.check(settings["export_schedule"] == "0 2 1 * *" and settings["export_format"] == "asr",
            "monthly asr archive schedule", settings)
    audit_params = audit["requests"][0]["params"]
    c.check(audit_params["EnableCommandAudit"] == "true" and audit_params["EnableSessionRecording"] == "true",
            "ModifyInstanceAuditConfig switches rendered", audit_params)

    print("")
    print("Summary: %d passed, %d failed" % (c.passed, c.failed))
    return 0 if c.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
