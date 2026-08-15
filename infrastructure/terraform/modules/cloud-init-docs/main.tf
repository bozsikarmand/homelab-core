terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init configuration for documentation site (nginx + VitePress)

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

package_update: true

packages:
  - nginx
  - git
  - curl
  - firewalld

runcmd:
  - systemctl enable --now firewalld
  - firewall-cmd --permanent --add-service=ssh
  - firewall-cmd --permanent --add-port=80/tcp
  - firewall-cmd --permanent --add-port=443/tcp
  - firewall-cmd --reload
  - mkdir -p /opt/docs /var/www/docs
  - chown -R ${var.username}:${var.username} /opt/docs /var/www/docs
  - touch /var/lib/cloud/instance/boot-finished

final_message: "Docs VM ready for provisioning after $UPTIME seconds"
EOF
}

output "user_data" {
  description = "Cloud-init user data for docs VM"
  value       = local.user_data
  sensitive   = true
}
