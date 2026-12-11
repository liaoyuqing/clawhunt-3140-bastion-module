locals {
  out_dir = var.rendered_dir != "" ? var.rendered_dir : "${path.root}/.bastion-controls"
  mode    = var.apply_security_controls ? "apply" : "dry-run"

  # Only the offline-computable spec goes into triggers_replace: instance_id is
  # unknown until apply, so keeping it out of the hash keeps plans deterministic.
  policy_sha = sha256(jsonencode(var.policy_spec))
  audit_sha  = sha256(jsonencode(var.audit_spec))

  script = "${path.module}/apply_controls.py"
}

# alicloud provider 2.3.x has no resources for bastion authorization rules,
# two-factor enforcement or audit configuration. These two objects close that
# gap at apply time: the local-exec provisioner calls the Bastionhost OpenAPI
# for the exact same spec that plan_assert.py and the payload assertions read.
resource "terraform_data" "bastion_policy_spec" {
  input = var.policy_spec

  triggers_replace = {
    spec_sha256 = local.policy_sha
    mode        = local.mode
    region      = var.region
  }

  provisioner "local-exec" {
    command = "${var.python_bin} \"${local.script}\" --kind policy --instance-id ${var.instance_id} --region ${var.region} --mode ${local.mode} --out-dir \"${local.out_dir}\""

    environment = {
      BASTION_SPEC_JSON = jsonencode(var.policy_spec)
    }
  }
}

resource "terraform_data" "bastion_audit_spec" {
  input = var.audit_spec

  triggers_replace = {
    spec_sha256 = local.audit_sha
    mode        = local.mode
    region      = var.region
  }

  provisioner "local-exec" {
    command = "${var.python_bin} \"${local.script}\" --kind audit --instance-id ${var.instance_id} --region ${var.region} --mode ${local.mode} --out-dir \"${local.out_dir}\""

    environment = {
      BASTION_SPEC_JSON = jsonencode(var.audit_spec)
    }
  }
}
