terraform {
  required_version = ">= 1.5.0"
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.111.1"
    }
  }
}

locals {
  # Minimal packages for proxy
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

  # Security packages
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

  # Generate cloud-init user-data
  user_data = yamlencode({
    hostname = var.hostname
    fqdn     = var.hostname
    timezone = var.timezone
    locale   = var.locale

    # Manage /etc/hosts
    manage_etc_hosts = true

    # User configuration - "default" keeps the distro's default user config
    users = concat(
      ["default"],
      [merge(
        {
          name                = var.username
          groups              = "wheel,adm,systemd-journal"
          sudo                = "ALL=(ALL) NOPASSWD:ALL"
          shell               = "/bin/bash"
          lock_passwd         = var.password_hash == null # false if password is set
          ssh_authorized_keys = var.ssh_authorized_keys
        },
        var.password_hash != null ? { passwd = var.password_hash } : {}
      )],
      [
        # Traefik user
        {
          name        = "traefik"
          system      = true
          shell       = "/bin/false"
          lock_passwd = true
        }
      ]
    )

    # Package management
    package_update  = true
    package_upgrade = true
    packages        = local.all_packages

    # NTP configuration
    ntp = {
      enabled = true
      servers = var.ntp_servers
    }

    # SSH - key only
    ssh_pwauth = false

    # Write files
    write_files = [
      # SSH hardening
      {
        path        = "/etc/ssh/sshd_config.d/99-hardening.conf"
        permissions = "0600"
        content     = <<-EOT
          # SSH Hardening - Proxy VM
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
      # fail2ban configuration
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

    # Run commands
    runcmd = [
      # Install EPEL based on OS type
      var.os_type == "oracle" ? "dnf install -y oracle-epel-release-el9 && dnf config-manager --enable ol9_developer_EPEL" : "dnf install -y epel-release",
      "dnf install -y htop fail2ban fail2ban-firewalld",

      # Enable services
      "systemctl daemon-reload",
      "systemctl enable --now qemu-guest-agent",
      "systemctl enable --now chronyd",
      "systemctl enable --now firewalld",
      "systemctl enable --now auditd",
      "systemctl enable --now fail2ban",

      # Add backend hosts to /etc/hosts
      length(var.backend_hosts) > 0 ? join(" && ", [for host, ip in var.backend_hosts : "echo '${ip} ${host}' >> /etc/hosts"]) : "true",

      # Firewall - Strict inbound, permissive outbound
      # SSH only for management - ADD SSH FIRST before setting DROP target
      "firewall-cmd --permanent --add-service=ssh",
      # Allow inbound HTTPS (Cloudflare Tunnel → Traefik)
      "firewall-cmd --permanent --add-port=443/tcp",
      # DROP all other inbound traffic
      "firewall-cmd --permanent --zone=public --set-target=DROP",
      "firewall-cmd --reload",

      # SELinux enforcing (ignore failure if SELinux is disabled in the image)
      "setenforce 1 || true",
      "sed -i 's/^SELINUX=.*/SELINUX=enforcing/' /etc/selinux/config",

      # Create directories for Traefik
      "mkdir -p /etc/traefik",
      "mkdir -p /etc/traefik/dynamic",
      "mkdir -p /etc/traefik/certs",
      "mkdir -p /var/log/traefik",

      # Podman short-name resolution (docker.io)
      "mkdir -p /etc/containers/registries.conf.d",
      "echo 'unqualified-search-registries = [\"docker.io\"]' > /etc/containers/registries.conf.d/99-homelab.conf",

      # Restart SSHD
      "systemctl restart sshd",
    ]

    final_message = "Proxy VM cloud-init completed after $UPTIME seconds"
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
