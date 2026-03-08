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

ssh_pwauth: true
%{endif~}

package_update: true
package_upgrade: true

packages:
  - podman
  - jq

runcmd:
  # Enable lingering for deploy user (rootless podman)
  - loginctl enable-linger ${var.username}
  # Create directories
  - mkdir -p /opt/openbao/data /opt/openbao/config /opt/openbao/logs
  - chown -R ${var.username}:${var.username} /opt/openbao
  # Open firewall ports
  - firewall-cmd --permanent --add-port=8200/tcp
  - firewall-cmd --permanent --add-port=8201/tcp
  - firewall-cmd --reload
  # Signal cloud-init completion
  - touch /var/lib/cloud/instance/boot-finished

final_message: "OpenBao VM ready for provisioning after $UPTIME seconds"
EOF
}

output "user_data" {
  description = "Cloud-init user data for OpenBao VM"
  value       = local.user_data
}
