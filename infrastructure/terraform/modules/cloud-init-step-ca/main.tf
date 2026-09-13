terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init payload for Step-CA certificate authority.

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
      "podman",
      "oracle-epel-release-el9",
      "podman-compose",
      "firewalld",
      "curl",
      "jq",
    ]

    runcmd = [
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",

      "mkdir -p /opt/step-ca/{certs,secrets,db}",
      "chown -R deploy:deploy /opt/step-ca",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=8443/tcp",
      "firewall-cmd --permanent --add-port=9000/tcp",
      "firewall-cmd --reload",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "Step-CA VM cloud-init completed after $UPTIME seconds"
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
