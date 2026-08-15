terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for documentation site (nginx + VitePress)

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

    package_update = true

    packages = ["nginx", "git", "curl", "firewalld"]

    runcmd = [
      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-service=ssh",
      "firewall-cmd --permanent --add-port=80/tcp",
      "firewall-cmd --permanent --add-port=443/tcp",
      "firewall-cmd --reload",
      "mkdir -p /opt/docs /var/www/docs",
      "chown -R ${var.username}:${var.username} /opt/docs /var/www/docs",
      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "Docs VM ready for provisioning after $UPTIME seconds"
  }

  user_config = merge(
    local.user_config_core,
    var.password_hash != null ? { ssh_pwauth = false } : {}
  )

  user_data = "#cloud-config\n${yamlencode(local.user_config)}"
}

output "user_data" {
  description = "Cloud-init user data for docs VM"
  value       = local.user_data
  sensitive   = true
}
