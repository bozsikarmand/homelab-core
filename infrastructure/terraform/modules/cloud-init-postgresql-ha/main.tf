# Cloud-init payload for PostgreSQL HA (Patroni + etcd + HAProxy) VM.
#
# Designed for enterprise deployments: runs on Oracle Linux 9, creates the
# deploy user, hardens SSH, and pre-installs the dependencies needed by the
# provisioner script.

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
      "openssl",
      "python3",
      "python3-pip",
      "python3-psycopg2",
      "postgresql16-server",
      "postgresql16-contrib",
      "haproxy",
      "socat",
    ]

    write_files = [
      {
        path        = "/etc/sysctl.d/99-postgresql.conf"
        permissions = "0644"
        content     = <<-EOT
vm.overcommit_memory = 1
vm.swappiness = 10
kernel.shmmax = 18446744073692774399
kernel.shmall = 18446744073692774399
fs.file-max = 2097152
EOT
      }
    ]

    runcmd = [
      # Hardening
      "sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config",
      "sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
      "systemctl restart sshd",

      # Kernel params
      "sysctl -p /etc/sysctl.d/99-postgresql.conf",

      # Create data directories and users
      "id etcd &>/dev/null || useradd -r -s /sbin/nologin etcd",
      "mkdir -p /var/lib/pgsql/data /var/lib/etcd /var/lib/haproxy",
      "chown -R postgres:postgres /var/lib/pgsql",
      "chown -R etcd:etcd /var/lib/etcd",

      # Firewall
      "systemctl enable --now firewalld",
      "firewall-cmd --permanent --add-port=5432/tcp", # PostgreSQL
      "firewall-cmd --permanent --add-port=5433/tcp", # HAProxy read/write
      "firewall-cmd --permanent --add-port=5434/tcp", # HAProxy read-only
      "firewall-cmd --permanent --add-port=2379/tcp", # etcd client
      "firewall-cmd --permanent --add-port=2380/tcp", # etcd peer
      "firewall-cmd --permanent --add-port=7000/tcp", # Patroni REST API
      "firewall-cmd --reload",

      # Install Patroni via pip (OL9 package is often outdated)
      "python3 -m pip install --upgrade pip",
      "python3 -m pip install patroni[etcd3] python-etcd",

      # Mark first boot finished
      "touch /var/lib/cloud/instance/boot-finished",
    ]

    final_message = "PostgreSQL HA VM cloud-init completed after $UPTIME seconds"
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
