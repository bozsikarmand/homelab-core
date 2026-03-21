# Cloud-init configuration for OpenBao secrets manager (Podman)
# Uses the base cloud-init module with OpenBao-specific packages and setup.

module "base" {
  source = "../cloud-init-base"

  hostname            = var.hostname
  username            = var.username
  ssh_authorized_keys = var.ssh_authorized_keys
  password_hash       = var.password_hash

  packages = ["podman", "jq"]

  runcmd = [
    "loginctl enable-linger ${var.username}",
    "mkdir -p /opt/openbao/data /opt/openbao/config /opt/openbao/logs",
    "chown -R ${var.username}:${var.username} /opt/openbao",
  ]
}

output "user_data" {
  description = "Cloud-init user data for OpenBao VM"
  value       = module.base.user_data
}
