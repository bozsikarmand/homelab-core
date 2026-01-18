terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.70.0"
    }
  }
}

locals {
  base_packages = [
    "qemu-guest-agent",
    "vim-enhanced",
    "curl",
    "wget",
    "tar",
    "gzip",
    "jq",
    "chrony",
  ]

  security_packages = [
    "firewalld",
    "audit",
    "policycoreutils-python-utils",
  ]

  all_packages = concat(
    local.base_packages,
    local.security_packages,
    var.extra_packages
  )

  user_data = yamlencode({
    hostname = var.hostname
    fqdn     = var.hostname
    timezone = var.timezone
    locale   = var.locale

    manage_etc_hosts = true

    users = concat(
      ["default"],
      [merge(
        {
          name                = var.username
          groups              = "wheel,adm,systemd-journal"
          sudo                = "ALL=(ALL) NOPASSWD:ALL"
          shell               = "/bin/bash"
          lock_passwd         = var.password_hash == null
          ssh_authorized_keys = var.ssh_authorized_keys
        },
        var.password_hash != null ? { passwd = var.password_hash } : {}
      )],
      [
        {
          name        = "headscale"
          system      = true
          shell       = "/bin/false"
          lock_passwd = true
        }
      ]
    )

    package_update  = true
    package_upgrade = true
    packages        = local.all_packages

    ntp = {
      enabled = true
      servers = var.ntp_servers
    }

    ssh_pwauth = false

    write_files = [
      {
        path        = "/etc/ssh/sshd_config.d/99-hardening.conf"
        permissions = "0600"
        content     = <<-EOT
          # SSH Hardening - Headscale VM
          PermitRootLogin no
          PasswordAuthentication no
          PubkeyAuthentication yes
          MaxAuthTries 3
          ClientAliveInterval 300
          ClientAliveCountMax 2
          X11Forwarding no
          AllowTcpForwarding yes
          AllowAgentForwarding no
          PermitEmptyPasswords no
        EOT
      },
      {
        path        = "/etc/fail2ban/jail.local"
        permissions = "0644"
        content     = <<-EOT
          [DEFAULT]
          bantime = 1h
          findtime = 10m
          maxretry = 5
          banaction = firewallcmd-rich-rules[actiontype="<multiport>"]

          [sshd]
          enabled = true
          port = 22
          filter = sshd
          logpath = /var/log/secure
          maxretry = 3
          bantime = 3600
        EOT
      },
    ]

    runcmd = [
      # Install EPEL based on OS type
      var.os_type == "oracle" ? "dnf install -y oracle-epel-release-el9" : "dnf install -y epel-release",
      "dnf install -y htop fail2ban fail2ban-firewalld",

      # Enable services
      "systemctl daemon-reload",
      "systemctl enable --now qemu-guest-agent",
      "systemctl enable --now chronyd",
      "systemctl enable --now firewalld",
      "systemctl enable --now auditd",
      "systemctl enable --now fail2ban",

      # Firewall - Allow Headscale ports
      "firewall-cmd --permanent --add-service=ssh",
      # Headscale gRPC/HTTP (via Cloudflare tunnel or direct)
      "firewall-cmd --permanent --add-port=443/tcp",
      "firewall-cmd --permanent --add-port=8080/tcp",
      # DERP server (for relaying when direct connection fails)
      "firewall-cmd --permanent --add-port=3478/udp",
      "firewall-cmd --reload",

      # SELinux enforcing
      "setenforce 1",
      "sed -i 's/^SELINUX=.*/SELINUX=enforcing/' /etc/selinux/config",

      # Create directories for Headscale
      "mkdir -p /etc/headscale",
      "mkdir -p /var/lib/headscale",

      "systemctl restart sshd",
    ]

    final_message = "Headscale VM cloud-init completed after $UPTIME seconds"
  })
}

output "user_data" {
  description = "Cloud-init user-data configuration"
  value       = "#cloud-config\n${local.user_data}"
}

output "user_data_base64" {
  description = "Cloud-init user-data configuration (base64 encoded)"
  value       = base64encode("#cloud-config\n${local.user_data}")
}
