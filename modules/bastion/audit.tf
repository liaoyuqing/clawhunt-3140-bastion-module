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
# settings that alicloud provider 2.3.x does not model. The settings below are
# planned and asserted; docs/audit-export.md lists the exact console/OpenAPI
# steps applied after terraform apply and the export-before-destroy procedure.
resource "terraform_data" "bastion_audit_spec" {
  input = local.audit_settings
}