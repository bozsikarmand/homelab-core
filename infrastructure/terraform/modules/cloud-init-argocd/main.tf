terraform {
  required_version = ">= 1.5.0"
}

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
      "kernel",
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

      # k3s kube-proxy needs iptables matches not present in the UEK kernel;
      # boot into the Red Hat Compatible Kernel instead.
      # rpm -q kernel lists EVERY installed RHCK kernel (the image ships two:
      # 570.12 and 687.54) — the raw substitution yields two lines and grubby
      # silently fails, leaving the VM on UEK and the provisioner wait
      # ("still on UEK kernel") timing out (observed 2026-10-12). Pick the
      # newest vmlinuz instead.
      "grubby --set-default \"$(ls -v /boot/vmlinuz-* | grep -v rescue | tail -1)\"",
      "grub2-mkconfig -o /boot/grub2/grub.cfg",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    # Reboot so the RHCK kernel becomes active before the provisioner runs.
    power_state = {
      mode    = "reboot"
      message = "Rebooting into Red Hat Compatible Kernel"
    }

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
