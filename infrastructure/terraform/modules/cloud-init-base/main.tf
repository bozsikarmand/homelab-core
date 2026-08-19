terraform {
  required_version = ">= 1.5.0"
}

# Base cloud-init configuration shared by all homelab VMs.
#
# Provides:
#   - Deploy user with passwordless sudo and SSH keys
#   - Package updates and common packages (curl, jq)
#   - Optional extra packages and runcmd entries
#   - Cloud-init completion signal (/var/lib/cloud/instance/boot-finished)
#
# Usage:
#   module "cloud_init" {
#     source              = "../cloud-init-base"
#     hostname            = "my-vm"
#     ssh_authorized_keys = var.ssh_public_keys
#     packages            = ["podman"]
#     runcmd              = ["loginctl enable-linger deploy"]
#   }

locals {
  base_packages = ["curl", "jq"]
  all_packages  = distinct(concat(local.base_packages, var.packages))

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
    packages        = local.all_packages
    runcmd          = concat(
      var.runcmd,
      [
        "mkdir -p /etc/containers/registries.conf.d",
        "echo 'unqualified-search-registries = [\"docker.io\"]' > /etc/containers/registries.conf.d/99-homelab.conf",
        "touch /var/lib/cloud/instance/boot-finished",
      ]
    )
    final_message   = "${var.hostname} ready for provisioning after $UPTIME seconds"
  }

  user_config = merge(
    local.user_config_core,
    var.password_hash != null ? { ssh_pwauth = false } : {}
  )

  user_data = "#cloud-config\n${yamlencode(local.user_config)}"
}

output "user_data" {
  description = "Cloud-init user data"
  value       = local.user_data
}
