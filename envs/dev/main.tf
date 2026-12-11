terraform {
  required_version = ">= 1.5.0"

  required_providers {
    alicloud = {
      source  = "aliyun/alicloud"
      version = "~> 2.3"
    }
  }
}

provider "alicloud" {
  region = "cn-hangzhou"

  # Plan-only example: fictional ids and credentials are used and terraform plan
  # performs no cloud call. Replace with real credentials from environment
  # variables (ALICLOUD_ACCESS_KEY / ALICLOUD_SECRET_KEY) before terraform apply.
  access_key             = "fictional-access-key"
  secret_key             = "fictional-secret-key"
  skip_region_validation = true
}

variable "apply_security_controls" {
  description = "false renders the control requests offline (dry-run); true sends them to the Bastionhost OpenAPI during apply."
  type        = bool
  default     = false
}

variable "python_bin" {
  description = "Python interpreter used by the control local-exec provisioner."
  type        = string
  default     = "python"
}

module "bastion" {
  source = "../../modules/bastion"

  name_prefix          = "memberspace-dev"
  vpc_id               = "vpc-fictional-0001"
  vswitch_id           = "vsw-fictional-app-01"
  license_code         = "fictional-license-code-0001"
  plan_code            = "cloudbastion"
  storage              = 2
  bandwidth            = 10
  enable_public_access = true
  admin_cidrs          = ["192.0.2.0/24", "203.0.113.0/24"]
  bastion_port         = 60022

  audit_retention_days  = 180
  audit_export_bucket   = "backups"
  audit_export_prefix   = "audit/"
  audit_export_schedule = "0 2 1 * *"

  # Host addresses come from the RFC 5737 documentation ranges, like the
  # admin CIDRs above; they are example values, not real hosts.
  app_hosts = [
    { name = "app-01", private_address = "192.0.2.11", account_name = "ops" },
    { name = "app-02", private_address = "192.0.2.12", account_name = "ops" },
  ]

  data_ops_hosts = [
    { name = "pg-core", private_address = "203.0.113.21", account_name = "dba" },
  ]

  host_account_password = "fictional-host-account-password"

  bastion_users = [
    { user_name = "ops_admin_demo", display_name = "Ops Admin (demo)", group = "ops_admin", password = "fictional-admin-password" },
    { user_name = "ops_readonly_demo", display_name = "Ops Readonly (demo)", group = "ops_readonly", password = "fictional-readonly-password" },
  ]

  tags = {
    workload = "memberspace-bastion"
    example  = "dev"
  }
}

output "bastion_instance_id" {
  value = module.bastion.instance_id
}

output "sg_bastion_id" {
  value = module.bastion.sg_bastion_id
}

output "bastion_policy_spec" {
  value = module.bastion.bastion_policy_spec
}

output "bastion_audit_spec" {
  value = module.bastion.bastion_audit_spec
}


module "bastion_controls" {
  source = "../../modules/bastion_controls"

  instance_id             = module.bastion.instance_id
  policy_spec             = module.bastion.bastion_policy_spec
  audit_spec              = module.bastion.bastion_audit_spec
  region                  = "cn-hangzhou"
  apply_security_controls = var.apply_security_controls
  python_bin              = var.python_bin
}

output "control_mode" {
  value = var.apply_security_controls ? "apply" : "dry-run"
}
output "admin_cidrs" {
  value = module.bastion.bastion_policy_spec.admin_cidrs
}