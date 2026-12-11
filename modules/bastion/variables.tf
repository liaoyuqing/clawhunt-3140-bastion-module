variable "name_prefix" {
  description = "Prefix used for the bastion security group and human-readable descriptions."
  type        = string
  default     = "memberspace"
}

variable "vpc_id" {
  description = "VPC that hosts the application subnet and the bastion security group."
  type        = string
}

variable "vswitch_id" {
  description = "Application subnet (vSwitch) where the managed bastion instance is deployed."
  type        = string
}

variable "security_group_ids" {
  description = "Additional security groups attached to the bastion instance besides the module-managed sg_bastion."
  type        = list(string)
  default     = []
}

variable "license_code" {
  description = "Bastionhost license code (purchased edition)."
  type        = string
  sensitive   = true
}

variable "plan_code" {
  description = "Bastionhost plan code: cloudbastion or cloudbastion_ha."
  type        = string
  default     = "cloudbastion"

  validation {
    condition     = contains(["cloudbastion", "cloudbastion_ha"], var.plan_code)
    error_message = "plan_code must be cloudbastion or cloudbastion_ha."
  }
}

variable "storage" {
  description = "Bastion storage in TB (audit recordings and command logs)."
  type        = number
  default     = 2
}

variable "bandwidth" {
  description = "Bastion public bandwidth in Mbit/s."
  type        = number
  default     = 10
}

variable "enable_public_access" {
  description = "Expose the bastion on a public endpoint restricted by admin_cidrs."
  type        = bool
  default     = true
}

variable "admin_cidrs" {
  description = "CIDR blocks allowed to reach the bastion port. Wildcard 0.0.0.0/0 and ::/0 are rejected."
  type        = list(string)

  validation {
    condition = length(var.admin_cidrs) > 0 && alltrue([
      for c in var.admin_cidrs : c != "0.0.0.0/0" && c != "::/0" && can(cidrhost(c, 0))
    ])
    error_message = "admin_cidrs must be a non-empty list of explicit CIDR blocks; 0.0.0.0/0 and ::/0 are not allowed."
  }
}

variable "bastion_port" {
  description = "TCP port of the bastion web/SSH endpoint."
  type        = number
  default     = 60022
}

variable "audit_retention_days" {
  description = "Audit retention in days. The delivery policy requires at least 180 days; values below 180 fail plan assertions."
  type        = number
  default     = 180

  validation {
    condition     = var.audit_retention_days >= 1 && var.audit_retention_days <= 3650
    error_message = "audit_retention_days must be between 1 and 3650."
  }
}

variable "audit_export_bucket" {
  description = "OSS bucket that receives the monthly audit archive."
  type        = string
  default     = "backups"
}

variable "audit_export_prefix" {
  description = "Object key prefix for archived audit records."
  type        = string
  default     = "audit/"

  validation {
    condition     = endswith(var.audit_export_prefix, "/")
    error_message = "audit_export_prefix must end with a slash."
  }
}

variable "audit_export_schedule" {
  description = "Cron expression of the monthly audit export (default: 02:00 on day 1)."
  type        = string
  default     = "0 2 1 * *"
}

variable "app_hosts" {
  description = "Application nodes managed in the app_hosts host group."
  type = list(object({
    name            = string
    private_address = string
    account_name    = optional(string, "ops")
  }))
  default = []
}

variable "data_ops_hosts" {
  description = "Database operation hosts in the data_ops host group (PostgreSQL 5432 forwarding goes through ops_admin)."
  type = list(object({
    name            = string
    private_address = string
    account_name    = optional(string, "dba")
  }))
  default = []
}

variable "host_account_password" {
  description = "Password for the generated host accounts. In production, prefer a secret manager or pre-created accounts."
  type        = string
  sensitive   = true
  default     = null
}

variable "bastion_users" {
  description = "Bastion users and their user group (ops_admin or ops_readonly)."
  type = list(object({
    user_name    = string
    display_name = string
    group        = string
    password     = optional(string)
  }))
  default = []

  validation {
    condition     = alltrue([for u in var.bastion_users : contains(["ops_admin", "ops_readonly"], u.group)])
    error_message = "Each bastion user must belong to ops_admin or ops_readonly."
  }
}

variable "readonly_allowed_host_groups" {
  description = "Host groups reachable by ops_readonly. The delivery contract allows app_hosts only."
  type        = list(string)
  default     = ["app_hosts"]
}

variable "readonly_allow_file_transfer" {
  description = "Allow ops_readonly to upload/download files. The delivery contract keeps this false."
  type        = bool
  default     = false
}

variable "require_mfa" {
  description = "Instance-level MFA enforcement flag expressed in the bastion policy spec. The delivery contract keeps this true."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags applied to created resources."
  type        = map(string)
  default     = {}
}
variable "host_share_key_name" {
  description = "Name of the host share key attached to the database host accounts."
  type        = string
  default     = "memberspace-admin-share"
}

variable "host_share_private_key" {
  description = "Key material for the host share key. Empty by default: supply it with TF_VAR_host_share_private_key at apply time so no key material lives in the repository."
  type        = string
  sensitive   = true
  default     = ""
}
