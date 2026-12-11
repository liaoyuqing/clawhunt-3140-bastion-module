locals {
  sg_name = "${var.name_prefix}-sg-bastion"

  # Authorization matrix consumed by docs/authorization-matrix.md, plan_assert.py,
  # modules/bastion_controls (which sends it to the OpenAPI at apply time) and the
  # post-apply conformance check. alicloud provider 2.3.x exposes no bastion
  # policy resource, so the module exports the spec and the controls module
  # turns it into real CreatePolicy/AddPolicyRule calls.
  authorization_rules = concat(
    [for g in var.readonly_allowed_host_groups : {
      user_group    = "ops_readonly"
      host_group    = g
      protocol      = "SSH"
      port          = 22
      file_upload   = var.readonly_allow_file_transfer
      file_download = var.readonly_allow_file_transfer
    }],
    [
      {
        user_group    = "ops_admin"
        host_group    = "app_hosts"
        protocol      = "SSH"
        port          = 22
        file_upload   = true
        file_download = true
      },
      {
        user_group    = "ops_admin"
        host_group    = "data_ops"
        protocol      = "PostgreSQL"
        port          = 5432
        file_upload   = false
        file_download = false
      },
    ]
  )

  policy_spec = {
    require_mfa       = var.require_mfa
    command_audit     = true
    session_recording = true
    bastion_port      = var.bastion_port
    admin_cidrs       = sort(var.admin_cidrs)
    rules             = local.authorization_rules
  }
}

resource "alicloud_security_group" "sg_bastion" {
  security_group_name = local.sg_name
  description         = "Bastion ingress restricted to admin CIDRs"
  vpc_id              = var.vpc_id
  security_group_type = "normal"
  tags                = var.tags
}

resource "alicloud_security_group_rule" "bastion_ingress" {
  for_each          = toset(var.admin_cidrs)
  security_group_id = alicloud_security_group.sg_bastion.id
  type              = "ingress"
  ip_protocol       = "tcp"
  port_range        = "${var.bastion_port}/${var.bastion_port}"
  cidr_ip           = each.value
  priority          = 1
  policy            = "accept"
  description       = "Managed bastion access from an approved admin CIDR"
}

# No bastion policy resource exists in provider 2.3.x. The spec is exported and
# applied by modules/bastion_controls (local-exec -> Bastionhost OpenAPI), and
# asserted by tests/plan_assert.py and tests/assert_control_payloads.py.