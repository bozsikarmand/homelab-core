terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for Infisical secrets manager (Rootless Podman)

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
    ssh_authorized_keys:
%{for key in var.ssh_authorized_keys~}
      - ${key}
%{endfor~}

package_update: true
package_upgrade: true

packages:
  - podman

runcmd:
  # Enable Oracle Linux 9 Developer EPEL repository for podman-compose
  - dnf config-manager --enable ol9_developer_EPEL || dnf install -y oracle-epel-release-el9
  - dnf install -y podman-compose
  # Enable lingering for rootless containers to run after logout
  - loginctl enable-linger ${var.username}
  # Create infisical directories
  - mkdir -p /opt/infisical/data
  - chown -R ${var.username}:${var.username} /opt/infisical
  # Open firewall port for Infisical web UI
  - firewall-cmd --permanent --add-port=8080/tcp
  - firewall-cmd --reload
  # Signal cloud-init completion
  - touch /var/lib/cloud/instance/boot-finished

final_message: "Infisical VM ready for provisioning after $UPTIME seconds"
EOF
}

output "user_data" {
  description = "Cloud-init user data for Infisical VM"
  value       = local.user_data
}
