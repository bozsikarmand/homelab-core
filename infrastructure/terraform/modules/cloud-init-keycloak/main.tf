# Cloud-init configuration for Keycloak IdP (Rootless Podman)
# Uses the base cloud-init module with Keycloak-specific packages and setup.

module "base" {
  source = "../cloud-init-base"

  hostname            = var.hostname
  username            = var.username
  ssh_authorized_keys = var.ssh_authorized_keys

  packages = ["podman"]

  runcmd = [
    "dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9",
    "dnf install -y podman-compose",
    "loginctl enable-linger ${var.username}",
    "mkdir -p /opt/keycloak/data/postgres",
    "chown -R ${var.username}:${var.username} /opt/keycloak",
  ]
}

output "user_data" {
  description = "Cloud-init user data for Keycloak VM"
  value       = module.base.user_data
}
