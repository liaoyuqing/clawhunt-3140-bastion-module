output "instance_id" {
  description = "Managed bastion instance id."
  value       = alicloud_bastionhost_instance.bastion.id
}

output "sg_bastion_id" {
  description = "Security group that only admits admin_cidrs on the bastion port."
  value       = alicloud_security_group.sg_bastion.id
}

output "instance_security_group_ids" {
  description = "Security groups attached to the bastion instance."
  value       = concat([alicloud_security_group.sg_bastion.id], var.security_group_ids)
}

output "host_group_ids" {
  description = "Host group ids keyed by group name."
  value       = local.host_group_ids
}

output "user_group_ids" {
  description = "User group ids keyed by group name."
  value       = local.user_group_ids
}

output "bastion_policy_spec" {
  description = "Planned authorization spec: MFA, command audit, recording, file transfer and the user-group x host-group matrix."
  value       = local.policy_spec
}

output "bastion_audit_spec" {
  description = "Planned audit spec: command audit, session recording, retention and monthly archive target."
  value       = local.audit_settings
}