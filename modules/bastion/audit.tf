locals {
  audit_settings = {
    command_audit        = true
    session_recording    = true
    audit_retention_days = var.audit_retention_days
    export = {
      bucket   = var.audit_export_bucket
      prefix   = var.audit_export_prefix
      schedule = var.audit_export_schedule
      format   = "asr"
    }
  }
}

# Command audit, session recording and the 180-day retention are bastion-side
# settings that alicloud provider 2.3.x does not model. This module exports the
# settings; modules/bastion_controls sends them to the OpenAPI during apply, and
# tests/plan_assert.py plus tests/assert_control_payloads.py assert both the spec
# and the rendered request body. docs/audit-export.md covers the export-before-
# destroy procedure.