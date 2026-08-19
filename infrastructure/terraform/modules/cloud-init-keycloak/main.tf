terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for Keycloak IdP (Rootless Podman)

locals {
  user_config = {
    hostname         = var.hostname
    fqdn             = var.hostname
    manage_etc_hosts = true

    users = [
      {
        name                = var.username
        groups              = "wheel"
        sudo                = "ALL=(ALL) NOPASSWD:ALL"
        shell               = "/bin/bash"
        ssh_authorized_keys = var.ssh_authorized_keys
      }
    ]

    package_update  = true
    package_upgrade = true

    packages = ["curl", "jq", "podman", "firewalld"]

    runcmd = [
      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=8080/tcp",
      "firewall-cmd --permanent --add-port=8443/tcp",
      "firewall-cmd --reload",
      "dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9",
      "dnf install -y podman-compose",
      "mkdir -p /etc/containers/registries.conf.d",
      "echo 'unqualified-search-registries = [\"docker.io\"]' > /etc/containers/registries.conf.d/99-homelab.conf",
      "loginctl enable-linger ${var.username}",
      "mkdir -p /opt/keycloak/data/postgres",
      "chown -R ${var.username}:${var.username} /opt/keycloak",
      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "Keycloak VM ready for provisioning after $UPTIME seconds"
  }

  user_data = "#cloud-config\n${yamlencode(local.user_config)}"
}

output "user_data" {
  description = "Cloud-init user data for Keycloak VM"
  value       = local.user_data
  sensitive   = true
}
