terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init payload for PowerDNS authoritative server.

locals {
  user_data = {
    hostname = var.hostname
    fqdn     = "${var.hostname}.${var.domain}"

    users = [
      {
        name                = "deploy"
        gecos               = "Deployment User"
        groups              = "wheel"
        sudo                = "ALL=(ALL) NOPASSWD:ALL"
        shell               = "/bin/bash"
        ssh_authorized_keys = var.ssh_authorized_keys
      }
    ]

    package_update  = true
    package_upgrade = false

    packages = [
      "oracle-epel-release-el9",
      "pdns",
      "pdns-backend-postgresql",
      "firewalld",
      "curl",
      "jq",
    ]

    runcmd = [
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",

      "mkdir -p /opt/powerdns",
      "chown -R deploy:deploy /opt/powerdns",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=53/tcp",
      "firewall-cmd --permanent --add-port=53/udp",
      "firewall-cmd --permanent --add-port=8081/tcp",
      "firewall-cmd --reload",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "PowerDNS VM cloud-init completed after $UPTIME seconds"
  }
}

output "user_data" {
  description = "Cloud-init user-data configuration"
  value       = "#cloud-config\n${yamlencode(local.user_data)}"
}

output "user_data_base64" {
  description = "Cloud-init user-data configuration (base64 encoded)"
  value       = base64encode("#cloud-config\n${yamlencode(local.user_data)}")
}
