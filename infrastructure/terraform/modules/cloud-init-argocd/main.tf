# Cloud-init payload for ArgoCD on k3s.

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
      "curl",
      "iptables",
      "firewalld",
      "container-selinux",
      "jq",
    ]

    runcmd = [
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",

      "mkdir -p /opt/argocd",
      "chown -R deploy:deploy /opt/argocd",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=6443/tcp",
      "firewall-cmd --permanent --add-port=10250/tcp",
      "firewall-cmd --permanent --add-port=30080/tcp",
      "firewall-cmd --permanent --add-port=30443/tcp",
      "firewall-cmd --permanent --add-port=2379/tcp",
      "firewall-cmd --permanent --add-port=2380/tcp",
      "firewall-cmd --permanent --add-port=8472/udp",
      "firewall-cmd --permanent --add-port=4789/udp",
      "firewall-cmd --permanent --add-port=51820/udp",
      "firewall-cmd --reload",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "ArgoCD VM cloud-init completed after $UPTIME seconds"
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
