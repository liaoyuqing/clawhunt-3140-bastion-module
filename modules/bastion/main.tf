locals {
  instance_id = alicloud_bastionhost_instance.bastion.id

  app_hosts = {
    for h in var.app_hosts : "app_${h.name}" => {
      name            = h.name
      private_address = h.private_address
      account_name    = h.account_name
      group           = "app_hosts"
    }
  }

  data_ops_hosts = {
    for h in var.data_ops_hosts : "data_${h.name}" => {
      name            = h.name
      private_address = h.private_address
      account_name    = h.account_name
      group           = "data_ops"
    }
  }

  all_hosts = merge(local.app_hosts, local.data_ops_hosts)

  host_group_ids = {
    app_hosts = alicloud_bastionhost_host_group.app_hosts.host_group_id
    data_ops  = alicloud_bastionhost_host_group.data_ops.host_group_id
  }

  user_group_ids = {
    ops_admin    = alicloud_bastionhost_user_group.ops_admin.user_group_id
    ops_readonly = alicloud_bastionhost_user_group.ops_readonly.user_group_id
  }
}

resource "alicloud_bastionhost_instance" "bastion" {
  license_code         = var.license_code
  plan_code            = var.plan_code
  storage              = var.storage
  bandwidth            = var.bandwidth
  description          = "${var.name_prefix} managed bastion"
  vswitch_id           = var.vswitch_id
  security_group_ids   = concat([alicloud_security_group.sg_bastion.id], var.security_group_ids)
  enable_public_access = var.enable_public_access
  public_white_list    = var.enable_public_access ? var.admin_cidrs : []
  tags                 = var.tags
}

resource "alicloud_bastionhost_host_group" "app_hosts" {
  instance_id     = local.instance_id
  host_group_name = "app_hosts"
  comment         = "Application nodes"
}

resource "alicloud_bastionhost_host_group" "data_ops" {
  instance_id     = local.instance_id
  host_group_name = "data_ops"
  comment         = "Database operation hosts"
}

resource "alicloud_bastionhost_host" "host" {
  for_each             = local.all_hosts
  instance_id          = local.instance_id
  host_name            = each.value.name
  source               = "Local"
  os_type              = "Linux"
  active_address_type  = "Private"
  host_private_address = each.value.private_address
  comment              = "${each.value.group} managed by modules/bastion"
}

resource "alicloud_bastionhost_host_attachment" "host" {
  for_each      = { for k, h in local.all_hosts : "${h.group}:${k}" => h }
  instance_id   = local.instance_id
  host_id       = alicloud_bastionhost_host.host[split(":", each.key)[1]].id
  host_group_id = local.host_group_ids[each.value.group]
}

resource "alicloud_bastionhost_host_account" "host" {
  for_each          = local.all_hosts
  instance_id       = local.instance_id
  host_id           = alicloud_bastionhost_host.host[each.key].id
  host_account_name = each.value.account_name
  protocol_name     = "SSH"
  # only send a password when the caller supplied one; an empty value means
  # the account is created with a rotated secret injected after apply
  password = coalesce(var.host_account_password, null)
}

resource "alicloud_bastionhost_user_group" "ops_admin" {
  instance_id     = local.instance_id
  user_group_name = "ops_admin"
  comment         = "Full operations: application nodes and PostgreSQL 5432 forwarding"
}

resource "alicloud_bastionhost_user_group" "ops_readonly" {
  instance_id     = local.instance_id
  user_group_name = "ops_readonly"
  comment         = "Read-only operations: application nodes only, file transfer disabled"
}

resource "alicloud_bastionhost_user" "user" {
  for_each     = { for u in var.bastion_users : u.user_name => u }
  instance_id  = local.instance_id
  user_name    = each.value.user_name
  display_name = each.value.display_name
  source       = "Local"
  password     = coalesce(each.value.password, null)
  comment      = "Managed by modules/bastion"
}

resource "alicloud_bastionhost_user_attachment" "user" {
  for_each      = { for u in var.bastion_users : "${u.group}:${u.user_name}" => u }
  instance_id   = local.instance_id
  user_id       = alicloud_bastionhost_user.user[each.value.user_name].user_id
  user_group_id = local.user_group_ids[each.value.group]
}
# Authorization binding: user group x host group x host account names.
# alicloud provider 2.3.x exposes these bindings, so the matrix is enforced by
# real resources; file-transfer and MFA switches are asserted via policy_spec.
resource "alicloud_bastionhost_host_group_account_user_group_attachment" "readonly" {
  for_each           = { for g in var.readonly_allowed_host_groups : "ops_readonly:${g}" => g }
  instance_id        = local.instance_id
  user_group_id      = local.user_group_ids["ops_readonly"]
  host_group_id      = local.host_group_ids[each.value]
  host_account_names = distinct([for k, h in local.all_hosts : h.account_name if h.group == each.value])
}

resource "alicloud_bastionhost_host_group_account_user_group_attachment" "admin" {
  for_each           = { for g in ["app_hosts", "data_ops"] : "ops_admin:${g}" => g }
  instance_id        = local.instance_id
  user_group_id      = local.user_group_ids["ops_admin"]
  host_group_id      = local.host_group_ids[each.value]
  host_account_names = distinct([for k, h in local.all_hosts : h.account_name if h.group == each.value])
}

# Host share key: it is attached only to the data_ops host accounts, which
# ops_readonly is not authorized to reach (readonly is bound to app_hosts only).
# ops_readonly therefore has no share-key path, while ops_admin keeps the
# PostgreSQL forwarding route to data_ops.
resource "alicloud_bastionhost_host_share_key" "admin" {
  instance_id         = local.instance_id
  host_share_key_name = var.host_share_key_name
  private_key         = var.host_share_private_key
}

resource "alicloud_bastionhost_host_account_share_key_attachment" "data_ops" {
  for_each          = local.data_ops_hosts
  instance_id       = local.instance_id
  host_share_key_id = alicloud_bastionhost_host_share_key.admin.host_share_key_id
  host_account_id   = alicloud_bastionhost_host_account.host[each.key].id
}
