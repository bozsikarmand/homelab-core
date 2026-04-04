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

  user_data = <<-EOF
#cloud-config
hostname: ${var.hostname}
fqdn: ${var.hostname}
manage_etc_hosts: true

users:
  - name: ${var.username}
    groups: wheel
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
%{if var.password_hash != null~}
    lock_passwd: false
    passwd: ${var.password_hash}
%{endif~}
    ssh_authorized_keys:
%{for key in var.ssh_authorized_keys~}
      - ${key}
%{endfor~}
%{if var.password_hash != null~}

ssh_pwauth: false
%{endif~}

package_update: true
package_upgrade: true

packages:
%{for pkg in local.all_packages~}
  - ${pkg}
%{endfor~}

runcmd:
%{for cmd in var.runcmd~}
  - ${cmd}
%{endfor~}
  # Signal cloud-init completion
  - touch /var/lib/cloud/instance/boot-finished

${var.extra_cloud_config}
final_message: "${var.hostname} ready for provisioning after $UPTIME seconds"
EOF
}

output "user_data" {
  description = "Cloud-init user data"
  value       = local.user_data
}
