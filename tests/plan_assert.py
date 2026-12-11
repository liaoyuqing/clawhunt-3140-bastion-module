#!/usr/bin/env python3
"""Assert the planned bastion state against the delivery contract.

Reads the JSON produced by "terraform show -json tfplan" and verifies:
  * sg_bastion admits only admin_cidrs on the bastion port (no wildcard)
  * the instance sits in the application vSwitch with public whitelist == admin_cidrs
  * host groups app_hosts / data_ops and user groups ops_admin / ops_readonly exist
  * the authorization matrix binds ops_readonly to app_hosts only and
    ops_admin to app_hosts (SSH 22) plus data_ops (PostgreSQL 5432)
  * ops_readonly file upload/download is disabled, MFA is required,
    command audit + session recording are on, retention >= 180 days and the
    monthly archive targets the backups bucket under the audit/ prefix

Exit code 0 means every assertion passed; exit code 1 lists the failures.
The negative fixture tests/negative flips the knobs and must make this fail.
"""
import argparse
import json
import sys


def parse_args():
    p = argparse.ArgumentParser(description="Assert terraform plan JSON for the bastion module")
    p.add_argument("--plan", default="plan.json")
    p.add_argument("--admin-cidrs", default="192.0.2.0/24,203.0.113.0/24")
    p.add_argument("--vswitch-id", default="vsw-fictional-app-01")
    p.add_argument("--bastion-port", type=int, default=60022)
    p.add_argument("--retention-min", type=int, default=180)
    p.add_argument("--export-bucket", default="backups")
    p.add_argument("--export-prefix", default="audit/")
    p.add_argument("--readonly-groups", default="app_hosts")
    return p.parse_args()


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
            print("FAIL %s%s" % (name, (" :: " + detail) if detail else ""))


def main():
    args = parse_args()
    with open(args.plan, encoding="utf-8") as fh:
        plan = json.load(fh)

    admin_cidrs = sorted(c.strip() for c in args.admin_cidrs.split(",") if c.strip())
    readonly_groups = sorted(g.strip() for g in args.readonly_groups.split(",") if g.strip())

    changes = {}
    for rc in plan.get("resource_changes", []):
        changes[rc["address"]] = rc["change"]

    def after(addr):
        return changes.get(addr, {}).get("after") or {}

    def unknown(addr):
        return changes.get(addr, {}).get("after_unknown") or {}

    c = Checker()

    sg_rules = {addr: ch for addr, ch in changes.items() if "alicloud_security_group_rule.bastion_ingress" in addr}
    actual_cidrs = set()
    wildcard = []
    bad_ports = []
    for addr, ch in sg_rules.items():
        a = ch.get("after") or {}
        if a.get("type") != "ingress":
            continue
        cidr = a.get("cidr_ip")
        actual_cidrs.add(cidr)
        if cidr in ("0.0.0.0/0", "::/0"):
            wildcard.append(cidr)
        if a.get("port_range") != "%d/%d" % (args.bastion_port, args.bastion_port):
            bad_ports.append("%s -> %s" % (addr, a.get("port_range")))
        if a.get("policy") != "accept" or a.get("ip_protocol") != "tcp":
            bad_ports.append("%s -> policy/protocol" % addr)
    c.check(len(sg_rules) > 0, "sg_bastion ingress rules exist")
    c.check(actual_cidrs == set(admin_cidrs), "ingress CIDRs equal admin_cidrs", "got=%s expected=%s" % (sorted(actual_cidrs), admin_cidrs))
    c.check(not wildcard, "no wildcard ingress CIDR", str(wildcard))
    c.check(not bad_ports, "ingress port/policy/protocol correct", "; ".join(bad_ports))

    sg_after = [changes[x].get("after") or {} for x in changes if "alicloud_security_group.sg_bastion" in x]
    sg_names = [a.get("security_group_name") or a.get("name") or "" for a in sg_after]
    c.check(any(n.endswith("-sg-bastion") for n in sg_names), "sg_bastion security group planned", str(sg_names))

    inst = {addr: ch for addr, ch in changes.items() if "alicloud_bastionhost_instance.bastion" in addr}
    c.check(len(inst) == 1, "bastion instance planned once")
    if inst:
        addr = list(inst)[0]
        a = after(addr)
        u = unknown(addr)
        c.check(a.get("vswitch_id") == args.vswitch_id, "instance deployed in application vSwitch", str(a.get("vswitch_id")))
        c.check(a.get("enable_public_access") is True, "public access enabled with whitelist", str(a.get("enable_public_access")))
        wl = a.get("public_white_list")
        c.check(wl is not None and sorted(wl) == admin_cidrs, "instance public whitelist equals admin_cidrs", str(wl))
        c.check(bool(u.get("security_group_ids")), "instance attaches the managed sg_bastion", str(u.get("security_group_ids")))
        c.check(a.get("plan_code") == "cloudbastion", "plan_code cloudbastion")
        try:
            bw = int(a.get("bandwidth") or 0)
        except (TypeError, ValueError):
            bw = 0
        c.check(bw > 0 and bw % 5 == 0, "bandwidth multiple of 5", str(a.get("bandwidth")))

    host_group_names = sorted((changes[x].get("after") or {}).get("host_group_name") for x in changes if "alicloud_bastionhost_host_group." in x)
    c.check(host_group_names == ["app_hosts", "data_ops"], "host groups app_hosts and data_ops", str(host_group_names))
    user_group_names = sorted((changes[x].get("after") or {}).get("user_group_name") for x in changes if "alicloud_bastionhost_user_group." in x)
    c.check(user_group_names == ["ops_admin", "ops_readonly"], "user groups ops_admin and ops_readonly", str(user_group_names))

    local_host_keys = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "alicloud_bastionhost_host.host[" in addr)
    host_att = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "alicloud_bastionhost_host_attachment.host[" in addr)
    expected_hosts = ["app_hosts:app_app-01", "app_hosts:app_app-02", "data_ops:data_pg-core"]
    c.check(host_att == expected_hosts, "hosts attached to expected groups", str(host_att))

    user_att = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "alicloud_bastionhost_user_attachment.user[" in addr)
    c.check(user_att == ["ops_admin:ops_admin_demo", "ops_readonly:ops_readonly_demo"], "users attached to expected groups", str(user_att))

    ro_att = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "host_group_account_user_group_attachment.readonly[" in addr)
    c.check(ro_att == ["ops_readonly:%s" % g for g in readonly_groups], "ops_readonly bound only to allowed host groups", str(ro_att))
    admin_att = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "host_group_account_user_group_attachment.admin[" in addr)
    c.check(admin_att == ["ops_admin:app_hosts", "ops_admin:data_ops"], "ops_admin bound to app_hosts and data_ops", str(admin_att))

    share_keys = [addr for addr in changes if "alicloud_bastionhost_host_share_key." in addr]
    c.check(len(share_keys) == 1, "host share key planned once", str(share_keys))
    share_att = sorted(addr.split('["')[1].rstrip('"]') for addr in changes if "alicloud_bastionhost_host_account_share_key_attachment." in addr)
    data_only = sorted(k for k in local_host_keys if k.startswith("data_"))
    c.check(share_att == data_only, "share key attached only to data_ops host accounts", str(share_att))

    spec = None
    for addr, ch in changes.items():
        if "terraform_data.bastion_policy_spec" in addr:
            spec = (ch.get("after") or {}).get("input")
    c.check(isinstance(spec, dict), "policy spec planned", str(type(spec)))
    if isinstance(spec, dict):
        c.check(spec.get("require_mfa") is True, "policy spec requires MFA", str(spec.get("require_mfa")))
        c.check(spec.get("command_audit") is True, "policy spec enables command audit")
        c.check(spec.get("session_recording") is True, "policy spec enables session recording")
        c.check(spec.get("bastion_port") == args.bastion_port, "policy spec bastion port", str(spec.get("bastion_port")))
        c.check(sorted(spec.get("admin_cidrs") or []) == admin_cidrs, "policy spec admin_cidrs", str(spec.get("admin_cidrs")))
        rules = {}
        for r in spec.get("rules") or []:
            rules[(r.get("user_group"), r.get("host_group"))] = r
        ro_keys = [k for k in rules if k[0] == "ops_readonly"]
        c.check(sorted(k[1] for k in ro_keys) == readonly_groups, "policy spec readonly host groups", str(sorted(k[1] for k in ro_keys)))
        for host_group in readonly_groups:
            r = rules.get(("ops_readonly", host_group)) or {}
            c.check(r.get("file_upload") is False and r.get("file_download") is False, "ops_readonly file transfer disabled on %s" % host_group, str(r))
        admin_app = rules.get(("ops_admin", "app_hosts")) or {}
        c.check(admin_app.get("port") == 22 and admin_app.get("protocol") == "SSH", "ops_admin SSH to app_hosts", str(admin_app))
        admin_db = rules.get(("ops_admin", "data_ops")) or {}
        c.check(admin_db.get("port") == 5432 and admin_db.get("protocol") == "PostgreSQL", "ops_admin PostgreSQL 5432 forwarding to data_ops", str(admin_db))

    audit = None
    for addr, ch in changes.items():
        if "terraform_data.bastion_audit_spec" in addr:
            audit = (ch.get("after") or {}).get("input")
    c.check(isinstance(audit, dict), "audit spec planned", str(type(audit)))
    if isinstance(audit, dict):
        c.check(audit.get("command_audit") is True, "command audit enabled")
        c.check(audit.get("session_recording") is True, "session recording enabled")
        c.check((audit.get("audit_retention_days") or 0) >= args.retention_min, "audit retention >= %d days" % args.retention_min, str(audit.get("audit_retention_days")))
        exp = audit.get("export") or {}
        c.check(exp.get("bucket") == args.export_bucket, "audit archive bucket", str(exp.get("bucket")))
        c.check(exp.get("prefix") == args.export_prefix, "audit archive prefix", str(exp.get("prefix")))
        c.check(exp.get("schedule") == "0 2 1 * *", "monthly audit archive schedule", str(exp.get("schedule")))
        c.check(exp.get("format") == "asr", "audit archive format asr", str(exp.get("format")))

    outputs = (plan.get("planned_values") or {}).get("outputs") or {}
    c.check("bastion_policy_spec" in outputs, "root output bastion_policy_spec present")
    c.check("bastion_audit_spec" in outputs, "root output bastion_audit_spec present")

    print("")
    print("Summary: %d passed, %d failed" % (c.passed, c.failed))
    return 0 if c.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())