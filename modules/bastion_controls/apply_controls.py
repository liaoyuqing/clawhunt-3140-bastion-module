#!/usr/bin/env python3
"""Render (and optionally send) the bastion control requests.

The authorization matrix, the two-factor requirement and the audit settings are
carried by modules/bastion_controls as terraform_data inputs and handed to this
script by the local-exec provisioner at apply time. Rendering is deterministic
and offline; --mode apply signs the very same request bodies and posts them to
the Bastionhost OpenAPI (2019-12-09). Everything here is standard library only,
so a workstation with Python 3 can run the renderer without extra packages.

Usage (dry-run writes <out-dir>/<kind>-requests.json and never opens a socket):
  python apply_controls.py --kind policy --instance-id <id> --region cn-hangzhou \
      --mode dry-run --out-dir .bastion-controls

The spec JSON is read from the BASTION_SPEC_JSON environment variable so the
provisioner never has to quote JSON inside a shell command.
"""
import argparse
import base64
import hashlib
import hmac
import json
import os
import sys
import uuid
from datetime import datetime, timezone
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen

API_VERSION = "2019-12-09"
ENDPOINT = "https://bastionhost.aliyuncs.com/"


def _pct(value):
    """Percent-encode per the RPC signature rules (RFC 3986, ~ unreserved)."""
    return quote(str(value), safe="~")


def _sha256(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def _rule_payload(rule):
    port = int(rule["port"])
    protocol = str(rule["protocol"])
    return {
        "instance_id": "${instance_id}",
        "policy_id": "${policy_id}",
        "rule_name": "%s-%s-%s" % (rule["user_group"], rule["host_group"], protocol.lower()),
        "rule_action": "Allow",
        "host_group_names": [rule["host_group"]],
        "user_group_names": [rule["user_group"]],
        "protocol": protocol,
        "port_range": "%d/%d" % (port, port),
        "file_upload": bool(rule["file_upload"]),
        "file_download": bool(rule["file_download"]),
    }


def render_policy(spec, region):
    """Normalized authorization payload plus the OpenAPI requests it becomes."""
    rules = [_rule_payload(r) for r in spec.get("rules") or []]
    policy = {
        "policy_name": "memberspace-ops-matrix",
        "priority": "60",
        "comment": "ops_readonly: application hosts only, file transfer disabled; ops_admin: application hosts and PostgreSQL 5432 forwarding",
    }
    requests = [{
        "action": "CreatePolicy",
        "params": {
            "InstanceId": "${instance_id}",
            "PolicyName": policy["policy_name"],
            "Priority": policy["priority"],
            "Comment": policy["comment"],
        },
    }]
    for r in rules:
        requests.append({
            "action": "AddPolicyRule",
            "params": {
                "InstanceId": "${instance_id}",
                "PolicyId": "${policy_id}",
                "RuleName": r["rule_name"],
                "RuleAction": r["rule_action"],
                "HostGroupIds": json.dumps(["${host_group_%s}" % r["host_group_names"][0]]),
                "UserGroupIds": json.dumps(["${user_group_%s}" % r["user_group_names"][0]]),
                "Protocol": r["protocol"],
                "PortRange": r["port_range"],
                "FileUpload": "true" if r["file_upload"] else "false",
                "FileDownload": "true" if r["file_download"] else "false",
            },
        })
    requests.append({
        "action": "ModifyInstanceTwoFactor",
        "params": {
            "InstanceId": "${instance_id}",
            "EnableTwoFactor": "true" if spec.get("require_mfa") else "false",
        },
    })
    return {
        "kind": "policy",
        "region": region,
        "api_version": API_VERSION,
        "spec_sha256": _sha256(spec),
        "operation": "CreatePolicy + AddPolicyRule + ModifyInstanceTwoFactor",
        "policy": policy,
        "rules": rules,
        "resolution": [
            {"operation": "ListHostGroups", "keys": sorted({r["host_group_names"][0] for r in rules})},
            {"operation": "ListUserGroups", "keys": sorted({r["user_group_names"][0] for r in rules})},
        ],
        "requests": requests,
    }


def render_mfa(spec, region):
    requests = [{
        "action": "ModifyInstanceTwoFactor",
        "params": {
            "InstanceId": "${instance_id}",
            "EnableTwoFactor": "true" if spec.get("require_mfa") else "false",
        },
    }]
    return {
        "kind": "mfa",
        "region": region,
        "api_version": API_VERSION,
        "spec_sha256": _sha256(spec),
        "operation": "ModifyInstanceTwoFactor",
        "require_mfa": bool(spec.get("require_mfa")),
        "requests": requests,
    }


def render_audit(spec, region):
    export = spec.get("export") or {}
    settings = {
        "command_audit": bool(spec.get("command_audit")),
        "session_recording": bool(spec.get("session_recording")),
        "retention_days": int(spec.get("audit_retention_days") or 0),
        "export_bucket": export.get("bucket") or "",
        "export_prefix": export.get("prefix") or "",
        "export_schedule": export.get("schedule") or "",
        "export_format": export.get("format") or "",
    }
    requests = [{
        "action": "ModifyInstanceAuditConfig",
        "params": {
            "InstanceId": "${instance_id}",
            "EnableCommandAudit": "true" if settings["command_audit"] else "false",
            "EnableSessionRecording": "true" if settings["session_recording"] else "false",
            "RetentionDays": str(settings["retention_days"]),
            "ExportBucket": settings["export_bucket"],
            "ExportPrefix": settings["export_prefix"],
            "ExportSchedule": settings["export_schedule"],
            "ExportFormat": settings["export_format"],
        },
    }]
    out = {
        "kind": "audit",
        "region": region,
        "api_version": API_VERSION,
        "spec_sha256": _sha256(spec),
        "operation": "ModifyInstanceAuditConfig",
        "settings": settings,
        "requests": requests,
    }
    return out


RENDERERS = {"policy": render_policy, "mfa": render_mfa, "audit": render_audit}


def _sign(params, secret):
    canonical = "&".join("%s=%s" % (_pct(k), _pct(params[k])) for k in sorted(params))
    digest = hmac.new((secret + "&").encode("utf-8"),
                      ("POST&%s&%s" % (_pct("/"), _pct(canonical))).encode("utf-8"),
                      hashlib.sha1).digest()
    return base64.b64encode(digest).decode("ascii")


def _post(access_key, secret, action, params, region):
    payload = {
        "Action": action,
        "Version": API_VERSION,
        "Format": "JSON",
        "AccessKeyId": access_key,
        "SignatureMethod": "HMAC-SHA1",
        "SignatureVersion": "1.0",
        "SignatureNonce": uuid.uuid4().hex,
        "Timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "RegionId": region,
    }
    payload.update(params)
    payload["Signature"] = _sign(payload, secret)
    body = "&".join("%s=%s" % (_pct(k), _pct(payload[k])) for k in payload).encode("ascii")
    req = Request(ENDPOINT, data=body, method="POST",
                  headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _credentials():
    key = os.environ.get("ALIBABA_CLOUD_ACCESS_KEY_ID") or os.environ.get("ALICLOUD_ACCESS_KEY")
    secret = os.environ.get("ALIBABA_CLOUD_ACCESS_KEY_SECRET") or os.environ.get("ALICLOUD_SECRET_KEY")
    if not key or not secret:
        raise SystemExit("apply mode needs ALIBABA_CLOUD_ACCESS_KEY_ID and ALIBABA_CLOUD_ACCESS_KEY_SECRET")
    return key, secret


def apply_requests(payload, access_key, secret, region):
    """Send the rendered requests, resolving group ids by name first."""
    ids = {}
    if payload.get("resolution"):
        listing = _post(access_key, secret, "ListHostGroups", {"InstanceId": payload["instance_id"]}, region)
        for item in listing.get("HostGroups") or []:
            ids["${host_group_%s}" % item.get("HostGroupName")] = item.get("HostGroupId")
        users = _post(access_key, secret, "ListUserGroups", {"InstanceId": payload["instance_id"]}, region)
        for item in users.get("UserGroups") or []:
            ids["${user_group_%s}" % item.get("UserGroupName")] = item.get("UserGroupId")
    ids["${instance_id}"] = payload["instance_id"]
    policy_id = None
    for request in payload["requests"]:
        params = {}
        for key, value in request["params"].items():
            text = value
            for token, real in ids.items():
                text = text.replace(token, real or "")
            if "${policy_id}" in text:
                text = text.replace("${policy_id}", policy_id or "")
            params[key] = text
        result = _post(access_key, secret, request["action"], params, region)
        if request["action"] == "CreatePolicy":
            policy_id = result.get("PolicyId")
        print("APPLIED %s -> %s" % (request["action"], json.dumps(result, sort_keys=True))[:400])
    return True


def main(argv=None):
    parser = argparse.ArgumentParser(description="Render or apply bastion control requests")
    parser.add_argument("--kind", required=True, choices=sorted(RENDERERS))
    parser.add_argument("--instance-id", default="${instance_id}")
    parser.add_argument("--region", default="cn-hangzhou")
    parser.add_argument("--mode", default="dry-run", choices=["dry-run", "apply"])
    parser.add_argument("--out-dir", default="")
    parser.add_argument("--spec-env", default="BASTION_SPEC_JSON")
    args = parser.parse_args(argv)

    raw = os.environ.get(args.spec_env)
    if not raw:
        print("ERROR: spec env %s is empty" % args.spec_env, file=sys.stderr)
        return 2
    spec = json.loads(raw)
    payload = RENDERERS[args.kind](spec, args.region)
    payload["instance_id"] = args.instance_id
    payload["mode"] = args.mode

    if args.out_dir:
        os.makedirs(args.out_dir, exist_ok=True)
        path = os.path.join(args.out_dir, "%s-requests.json" % args.kind)
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, indent=2, sort_keys=True)
            fh.write("\n")
        print("RENDERED kind=%s requests=%d out=%s" % (args.kind, len(payload["requests"]), path))
    else:
        print(json.dumps(payload, indent=2, sort_keys=True))

    if args.mode == "dry-run":
        print("DRY-RUN %s: %d request(s) rendered, nothing sent" % (args.kind, len(payload["requests"])))
        return 0

    access_key, secret = _credentials()
    try:
        apply_requests(payload, access_key, secret, args.region)
    except (HTTPError, URLError) as exc:
        print("APPLY FAILED %s: %s" % (args.kind, exc), file=sys.stderr)
        return 3
    print("APPLIED %s" % args.kind)
    return 0


if __name__ == "__main__":
    sys.exit(main())
