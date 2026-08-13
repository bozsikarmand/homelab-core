terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

locals {
  bastion_key_path = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
}

# Upload installation scripts
resource "null_resource" "upload_scripts" {
  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "remote-exec" {
    inline = [
      "sudo mkdir -p /opt/install/scripts",
      "sudo chown -R ${var.ssh_user}:${var.ssh_user} /opt/install",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/opt/install/scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /opt/install/scripts/*.sh",
    ]
  }
}

# Install Traefik
resource "null_resource" "install_traefik" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  # Upload Cloudflare Origin Certificate via file if provided
  provisioner "file" {
    content     = var.cloudflare_origin_cert != "" ? var.cloudflare_origin_cert : "# No certificate provided"
    destination = "/tmp/cf_origin_cert.pem"
  }

  provisioner "file" {
    content     = var.cloudflare_origin_key != "" ? var.cloudflare_origin_key : "# No key provided"
    destination = "/tmp/cf_origin_key.pem"
  }

  provisioner "file" {
    content     = <<-EOF
TRAEFIK_VERSION='${replace(var.traefik_version, "'", "'\\''")}'
TRAEFIK_CONFIG_DIR='${replace(var.traefik_config_dir, "'", "'\\''")}'
DOMAIN='${replace(var.domain, "'", "'\\''")}'
CLOUDFLARE_ONLY='${replace(var.warp_access_enabled ? "false" : "true", "'", "'\\''")}'
CF_ORIGIN_CERT_FILE='${replace(var.cloudflare_origin_cert != "" && var.cloudflare_origin_key != "" ? "/tmp/cf_origin_cert.pem" : "", "'", "'\\''")}'
CF_ORIGIN_KEY_FILE='${replace(var.cloudflare_origin_cert != "" && var.cloudflare_origin_key != "" ? "/tmp/cf_origin_key.pem" : "", "'", "'\\''")}'
HTTP_PROVIDER_URL='${replace(var.http_provider_url, "'", "'\\''")}'
EOF
    destination = "/tmp/traefik.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_origin_cert.pem /tmp/cf_origin_key.pem",
      "set -a; . /tmp/traefik.env; set +a; sudo /opt/install/scripts/install-traefik.sh; shred -u /tmp/traefik.env 2>/dev/null || rm -f /tmp/traefik.env",
      "shred -u /tmp/cf_origin_cert.pem 2>/dev/null || rm -f /tmp/cf_origin_cert.pem",
      "shred -u /tmp/cf_origin_key.pem 2>/dev/null || rm -f /tmp/cf_origin_key.pem",
    ]
  }
}

# Upload dynamic routing configurations
resource "null_resource" "upload_routing_configs" {
  depends_on = [null_resource.install_traefik]

  for_each = var.routing_configs

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = each.value
    destination = "/tmp/${each.key}.yml"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo mv /tmp/${each.key}.yml ${var.traefik_config_dir}/dynamic/${each.key}.yml",
      "sudo chown traefik:traefik ${var.traefik_config_dir}/dynamic/${each.key}.yml",
    ]
  }
}

# Install Cloudflare Tunnel
resource "null_resource" "install_cloudflared" {
  count      = var.cloudflare_tunnel_enabled ? 1 : 0
  depends_on = [null_resource.install_traefik]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = var.cloudflare_tunnel_token
    destination = "/tmp/cf_tunnel_token.txt"
  }

  provisioner "file" {
    content     = <<-EOF
# install-cloudflared.sh reads its token from --token-file (legacy arg parsing)
EOF
    destination = "/tmp/cloudflared.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_tunnel_token.txt",
      "set -a; . /tmp/cloudflared.env; set +a; sudo /opt/install/scripts/install-cloudflared.sh --token-file /tmp/cf_tunnel_token.txt; shred -u /tmp/cloudflared.env 2>/dev/null || rm -f /tmp/cloudflared.env",
    ]
  }
}

# Setup WARP access (optional)
resource "null_resource" "setup_warp_access" {
  count      = var.warp_access_enabled ? 1 : 0
  depends_on = [null_resource.install_cloudflared]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = <<-EOF
PROXY_HOST='${replace(var.ssh_host, "'", "'\\''")}'
EOF
    destination = "/tmp/warp-access.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/warp-access.env; set +a; sudo /opt/install/scripts/setup-warp-access.sh; shred -u /tmp/warp-access.env 2>/dev/null || rm -f /tmp/warp-access.env",
    ]
  }
}

# Finalize proxy installation
resource "null_resource" "finalize_proxy" {
  depends_on = [
    null_resource.install_traefik,
    null_resource.upload_routing_configs,
    null_resource.install_cloudflared,
    null_resource.setup_warp_access,
  ]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = <<-EOF
EOF
    destination = "/tmp/proxy-finalize.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/proxy-finalize.env; set +a; sudo /opt/install/scripts/finalize-proxy.sh; shred -u /tmp/proxy-finalize.env 2>/dev/null || rm -f /tmp/proxy-finalize.env",
    ]
  }
}
