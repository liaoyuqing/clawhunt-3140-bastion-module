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
  region                 = "cn-hangzhou"
  access_key             = "fictional-access-key"
  secret_key             = "fictional-secret-key"
  skip_region_validation = true
}

module "bastion" {
  source = "../../modules/bastion"

  name_prefix  = "memberspace-dev"
  vpc_id       = "vpc-fictional-0001"
  vswitch_id   = "vsw-fictional-app-01"
  license_code = "fictional-license-code-0001"
  admin_cidrs  = ["0.0.0.0/0"]

  app_hosts      = [{ name = "app-01", private_address = "198.51.100.11", account_name = "ops" }]
  data_ops_hosts = [{ name = "pg-core", private_address = "198.51.100.21", account_name = "dba" }]

  bastion_users = [
    { user_name = "ops_admin_demo", display_name = "Ops Admin (demo)", group = "ops_admin", password = "fictional-admin-password" },
    { user_name = "ops_readonly_demo", display_name = "Ops Readonly (demo)", group = "ops_readonly", password = "fictional-readonly-password" },
  ]

  host_account_password = "fictional-host-account-password"

  # Deliberately violates the delivery contract: wildcard admin CIDR.
}

output "bastion_policy_spec" {
  value = module.bastion.bastion_policy_spec
}

output "bastion_audit_spec" {
  value = module.bastion.bastion_audit_spec
}