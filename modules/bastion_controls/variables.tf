variable "instance_id" {
  description = "Managed bastion instance id; resolved by modules/bastion before this module runs."
  type        = string
}

variable "policy_spec" {
  description = "Authorization matrix spec produced by modules/bastion."
  type        = any
}

variable "audit_spec" {
  description = "Audit configuration spec produced by modules/bastion."
  type        = any
}

variable "region" {
  description = "Region used for the OpenAPI endpoint."
  type        = string
}

variable "apply_security_controls" {
  description = "false renders requests only (--mode dry-run); true sends them to the bastion OpenAPI at apply time."
  type        = bool
  default     = false
}

variable "python_bin" {
  description = "Python interpreter used by the local-exec provisioner."
  type        = string
  default     = "python"
}

variable "rendered_dir" {
  description = "Directory that receives the rendered request bodies. Defaults to <root>/.bastion-controls."
  type        = string
  default     = ""
}

