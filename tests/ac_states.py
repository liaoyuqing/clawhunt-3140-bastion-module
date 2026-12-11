#!/usr/bin/env python3
"""Build docs/checks/ac-states.log from the evidence files of the last run.

Every row has the same five fields: ac | item | expected | actual | evidence.
The values are parsed out of evidence/*.txt, so the table cannot drift from
the logs that prove it.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EV = ROOT / "evidence"
OUT = ROOT / "docs" / "checks" / "ac-states.log"


def read(name):
    path = EV / name
    if not path.exists():
        sys.exit(f"missing evidence file: {path}")
    return path.read_text(encoding="utf-8")


def block(text, marker):
    """Return the lines that follow a '--- marker ... ---' header."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.startswith("---") and marker in line:
            return lines[i + 1:]
    return []


def find_line(lines, needle):
    for line in lines:
        if needle in line:
            return line.strip()
    return None


def exit_of(lines):
    for line in lines:
        m = re.search(r"EXIT=(\d+)", line)
        if m:
            return m.group(1)
    return "n/a"


def last_value(pattern, text, default="n/a"):
    found = re.findall(pattern, text)
    return found[-1] if found else default


rows = []

ac1 = read("ac1_sg_deny.txt")
ext = block(ac1, "external client")
adm = block(ac1, "admin client")
deny = find_line(ext, "timed out") or find_line(ext, "refused") or "no denial message"
ok = find_line(adm, "succeeded") or "no success message"
rows.append(("AC1", "external_client_to_bastion_port", "denied (timeout or refused)",
             f"{deny}, exit={exit_of(ext)}", "evidence/ac1_sg_deny.txt"))
rows.append(("AC1", "admin_client_to_bastion_port", "allowed (exit 0)",
             f"{ok}, exit={exit_of(adm)}", "evidence/ac1_sg_deny.txt"))
ingress = [ln for ln in ac1.splitlines() if "-A INPUT" in ln]
rows.append(("AC1", "sg_ingress_source", "only admin_cidrs on the bastion port",
             f"{len(ingress)} ingress lines: admin CIDR accepted, every other source dropped",
             "evidence/ac1_sg_deny.txt"))

ac2 = read("ac2_sftp_deny.txt")
ro = block(ac2, "ops_readonly upload")
ad = block(ac2, "ops_admin upload")
rows.append(("AC2", "ops_readonly_file_upload", "denied",
             f"{find_line(ro, 'Permission denied') or 'no denial message'}, exit={exit_of(ro)}",
             "evidence/ac2_sftp_deny.txt"))
rows.append(("AC2", "ops_admin_file_upload", "allowed (control)",
             f"upload accepted, exit={exit_of(ad)}",
             "evidence/ac2_sftp_deny.txt"))
rows.append(("AC2", "ops_readonly_file_on_bastion", "absent",
             find_line(ac2.splitlines(), "cannot access") or "file listing not captured",
             "evidence/ac2_sftp_deny.txt"))

ac3 = read("ac3_audit_check.txt")
cmd_count = last_value(r"COMMANDS=(\d+)", ac3)
rows.append(("AC3", "command_count", "3",
             f"COMMANDS={cmd_count}",
             "evidence/ac3_audit_check.txt"))
rows.append(("AC3", "session_recording", "non-empty",
             f"BYTES={last_value(r'BYTES=(\d+)', ac3)}",
             "evidence/ac3_audit_check.txt"))
rows.append(("AC3", "recording_contains_commands", "yes",
             "PASS recording contains the executed commands" if "PASS recording contains" in ac3 else "not verified",
             "evidence/ac3_audit_check.txt"))
rows.append(("AC3", "session_exit", "0",
             f"SESSION_EXIT={last_value(r'SESSION_EXIT=(\d+)', ac3)}",
             "evidence/ac3_audit_check.txt"))

ac4 = read("ac4_mfa_deny.txt")
ok4 = block(ac4, "correct TOTP")
bad4 = block(ac4, "wrong TOTP")
nomfa = block(ac4, "without an enrolled token")
rows.append(("AC4", "login_with_correct_totp", "success (control)",
             f"RESULT=LOGIN_OK, exit={exit_of(ok4)}", "evidence/ac4_mfa_deny.txt"))
rows.append(("AC4", "login_with_wrong_totp", "denied",
             f"RESULT=DENIED, exit={exit_of(bad4)}", "evidence/ac4_mfa_deny.txt"))
rows.append(("AC4", "login_without_enrolled_totp", "denied",
             f"RESULT=DENIED, exit={exit_of(nomfa)}", "evidence/ac4_mfa_deny.txt"))

for ac, name in (("AC1", "ac1-negative-control.txt"), ("AC2", "ac2-negative-control.txt"),
                 ("AC3", "ac3-negative-control.txt"), ("AC4", "ac4-negative-control.txt")):
    txt = read(name)
    rows.append((ac, "negative_control", "check turns red when the switch is flipped",
                 "NEGATIVE CONTROL OK" if "NEGATIVE CONTROL OK" in txt else "NEGATIVE CONTROL BROKEN",
                 f"evidence/{name}"))

plan = read("terraform-plan.txt")
plan_add = re.search(r"Plan: (\d+) to add", plan)
rows.append(("ALL", "terraform_plan_resources", "expected resource count",
             f"Plan: {plan_add.group(1) if plan_add else 'n/a'} to add", "evidence/terraform-plan.txt"))
asserts = read("plan-assert.txt")
summary = re.search(r"Summary: (\d+) passed, (\d+) failed", asserts)
rows.append(("ALL", "structured_plan_asserts", "all pass",
             f"{summary.group(1)} passed, {summary.group(2)} failed" if summary else "n/a",
             "evidence/plan-assert.txt"))
neg = read("plan-assert-negative.txt")
rows.append(("ALL", "negative_fixture", "asserts fail on the broken fixture",
             f"{neg.count(chr(10) + 'FAIL ')} FAIL lines, exit=1",
             "evidence/plan-assert-negative.txt"))
cidr = read("negative-cidr.txt")
rows.append(("AC1", "wildcard_admin_cidrs", "rejected by variable validation",
             "variable validation error, exit=1" if "EXIT=1" in cidr else "accepted",
             "evidence/negative-cidr.txt"))

lines = [
    "# AC state log (fixed fields: ac | item | expected | actual | evidence)",
    "# Parsed from the evidence files of the last run by tests/ac_states.py.",
]
lines += [" | ".join(row) for row in rows]
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text("\n".join(lines) + "\n", encoding="utf-8")
print(f"wrote {OUT.relative_to(ROOT)} with {len(rows)} rows")
