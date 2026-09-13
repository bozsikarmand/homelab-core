terraform {
  required_version = ">= 1.5.0"
}

# Cloud-init payload for the centralized monitoring stack.
#
# Runs VictoriaMetrics (metrics), Loki (logs) and Grafana (visualisation) as
# Podman containers on a single Oracle Linux 9 VM.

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

      "mkdir -p /opt/monitoring/{victoriametrics,loki,grafana/{data,provisioning/datasources,provisioning/dashboards}}",
      "chown -R deploy:deploy /opt/monitoring",

      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=8428/tcp", # VictoriaMetrics
      "firewall-cmd --permanent --add-port=3100/tcp", # Loki
      "firewall-cmd --permanent --add-port=3000/tcp", # Grafana
      "firewall-cmd --reload",

      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "Monitoring stack VM cloud-init completed after $UPTIME seconds"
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
