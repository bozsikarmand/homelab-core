terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init payload for a native WireGuard VPN server.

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
      "wireguard-tools",
      "iptables",
      "iptables-services",
      "firewalld",
      "curl",
      "jq",
      "openssl",
    ]

    runcmd = [
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",

      "mkdir -p /etc/wireguard /opt/wireguard",
      "chmod 700 /etc/wireguard",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=51820/udp",
      "firewall-cmd --permanent --add-masquerade",
      "firewall-cmd --reload",

      # Enable IP forwarding
      "echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-wireguard.conf",
      "echo 'net.ipv6.conf.all.forwarding = 1' >> /etc/sysctl.d/99-wireguard.conf",
      "sysctl -p /etc/sysctl.d/99-wireguard.conf",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "WireGuard VPN VM cloud-init completed after $UPTIME seconds"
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
