terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for OpenBao secrets manager (Podman)

locals {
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
  - curl
  - jq
  - podman

runcmd:
  - loginctl enable-linger ${var.username}
  - mkdir -p /opt/openbao/data /opt/openbao/config /opt/openbao/logs
  - chown -R ${var.username}:${var.username} /opt/openbao
  - touch /var/lib/cloud/instance/boot-finished

final_message: "OpenBao VM ready for provisioning after $UPTIME seconds"
EOF
}

output "user_data" {
  description = "Cloud-init user data for OpenBao VM"
  value       = local.user_data
  sensitive   = true
}
