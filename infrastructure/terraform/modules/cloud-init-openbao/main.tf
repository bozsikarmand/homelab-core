terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for OpenBao secrets manager (Podman)

locals {
  user_config_core = {
    hostname         = var.hostname
    fqdn             = var.hostname
    manage_etc_hosts = true

    users = [
      merge(
        {
          name                = var.username
          groups              = "wheel"
          sudo                = "ALL=(ALL) NOPASSWD:ALL"
          shell               = "/bin/bash"
          ssh_authorized_keys = var.ssh_authorized_keys
        },
        var.password_hash != null ? {
          lock_passwd = false
          passwd      = var.password_hash
        } : {}
      )
    ]

    package_update  = true
    package_upgrade = true

    packages = ["curl", "jq", "podman"]

    runcmd = [
      "loginctl enable-linger ${var.username}",
      "mkdir -p /opt/openbao/data /opt/openbao/config /opt/openbao/logs",
      "chown -R ${var.username}:${var.username} /opt/openbao",
      "mkdir -p /etc/containers/registries.conf.d",
      "echo 'unqualified-search-registries = [\"docker.io\"]' > /etc/containers/registries.conf.d/99-homelab.conf",
      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "OpenBao VM ready for provisioning after $UPTIME seconds"
  }

  user_config = merge(
    local.user_config_core,
    var.password_hash != null ? { ssh_pwauth = false } : {}
  )

  user_data = "#cloud-config\n${yamlencode(local.user_config)}"
}

output "user_data" {
  description = "Cloud-init user data for OpenBao VM"
  value       = local.user_data
  sensitive   = true
}
