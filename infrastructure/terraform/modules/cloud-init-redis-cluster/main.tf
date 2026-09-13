terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init payload for a Redis Cluster node.
#
# Each node runs two Redis instances: one master (6379) and one replica (6380).
# The actual cluster formation happens in the provisioner module after all nodes
# are reachable.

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
      "firewalld",
      "curl",
      "jq",
      "redis",
      "podman-compose",
      "oracle-epel-release-el9",
    ]

    write_files = [
      {
        path        = "/etc/sysctl.d/99-redis.conf"
        permissions = "0644"
        content     = <<-EOT
vm.overcommit_memory = 1
net.core.somaxconn = 65535
EOT
      }
    ]

    runcmd = [
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",
      "sysctl -p /etc/sysctl.d/99-redis.conf",

      "mkdir -p /opt/redis/data/master /opt/redis/data/replica /opt/redis/config",
      "chown -R deploy:deploy /opt/redis",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=6379/tcp",
      "firewall-cmd --permanent --add-port=6380/tcp",
      "firewall-cmd --permanent --add-port=16379/tcp",
      "firewall-cmd --permanent --add-port=16380/tcp",
      "firewall-cmd --reload",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "Redis Cluster node cloud-init completed after $UPTIME seconds"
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
