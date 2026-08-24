terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
  }
}

locals {
  bastion_key_path = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
}

# Wait for cloud-init to complete before running any provisioners
resource "null_resource" "wait_for_cloud_init" {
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
      "echo 'Waiting for cloud-init to complete...'",
      "for i in $(seq 1 60); do if [ -f /var/lib/cloud/instance/boot-finished ]; then echo 'cloud-init finished'; exit 0; fi; echo \"waiting for cloud-init ($i/60)...\"; sleep 5; done; echo 'ERROR: cloud-init did not finish'; exit 1",
    ]
  }
}

# Upload installation scripts
resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]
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
      "sudo chown -R \"$(whoami):$(whoami)\" /opt/install",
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
TRAEFIK_VERSION=$(printf '%s' '${base64encode(var.traefik_version)}' | base64 -d)
TRAEFIK_CONFIG_DIR=$(printf '%s' '${base64encode(var.traefik_config_dir)}' | base64 -d)
DOMAIN=$(printf '%s' '${base64encode(var.domain)}' | base64 -d)
CLOUDFLARE_ONLY=$(printf '%s' '${base64encode(var.warp_access_enabled ? "false" : "true")}' | base64 -d)
CF_ORIGIN_CERT_FILE=$(printf '%s' '${base64encode(var.cloudflare_origin_cert != "" && var.cloudflare_origin_key != "" ? "/tmp/cf_origin_cert.pem" : "")}' | base64 -d)
CF_ORIGIN_KEY_FILE=$(printf '%s' '${base64encode(var.cloudflare_origin_cert != "" && var.cloudflare_origin_key != "" ? "/tmp/cf_origin_key.pem" : "")}' | base64 -d)
HTTP_PROVIDER_URL=$(printf '%s' '${base64encode(var.http_provider_url)}' | base64 -d)
EOF
    destination = "/tmp/traefik.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_origin_cert.pem /tmp/cf_origin_key.pem",
      "set -a; . /tmp/traefik.env; set +a; sudo -E /opt/install/scripts/install-traefik.sh; shred -u /tmp/traefik.env 2>/dev/null || rm -f /tmp/traefik.env",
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

  provisioner "file" {
    content     = <<-EOF
CONFIG_NAME=$(printf '%s' '${base64encode(each.key)}' | base64 -d)
TRAEFIK_CONFIG_DIR=$(printf '%s' '${base64encode(var.traefik_config_dir)}' | base64 -d)
EOF
    destination = "/tmp/proxy-routing-${each.key}.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/proxy-routing-${each.key}.env; set +a; sudo mv /tmp/\"$CONFIG_NAME.yml\" \"$TRAEFIK_CONFIG_DIR/dynamic/$CONFIG_NAME.yml\"; sudo chown traefik:traefik \"$TRAEFIK_CONFIG_DIR/dynamic/$CONFIG_NAME.yml\"; shred -u /tmp/proxy-routing-${each.key}.env 2>/dev/null || rm -f /tmp/proxy-routing-${each.key}.env",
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
    content     = var.cloudflare_tunnel_token != "" ? var.cloudflare_tunnel_token : "# rendered token file is used instead"
    destination = "/tmp/cf_tunnel_token.txt"
  }

  provisioner "file" {
    content     = <<-EOF
CLOUDFLARE_TUNNEL_TOKEN_FILE=$(printf '%s' '${base64encode(var.cloudflare_tunnel_token_file)}' | base64 -d)
EOF
    destination = "/tmp/cloudflared.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_tunnel_token.txt",
      "set -a; . /tmp/cloudflared.env; set +a; if [[ -s \"$CLOUDFLARE_TUNNEL_TOKEN_FILE\" ]]; then sudo -E /opt/install/scripts/install-cloudflared.sh --token-file \"$CLOUDFLARE_TUNNEL_TOKEN_FILE\"; elif [[ -s /tmp/cf_tunnel_token.txt ]]; then sudo -E /opt/install/scripts/install-cloudflared.sh --token-file /tmp/cf_tunnel_token.txt; else echo 'ERROR: No Cloudflare Tunnel token available (neither rendered file nor legacy tfvar)'; exit 1; fi; shred -u /tmp/cf_tunnel_token.txt 2>/dev/null || rm -f /tmp/cf_tunnel_token.txt; shred -u /tmp/cloudflared.env 2>/dev/null || rm -f /tmp/cloudflared.env",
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
PROXY_HOST=$(printf '%s' '${base64encode(var.ssh_host)}' | base64 -d)
EOF
    destination = "/tmp/warp-access.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/warp-access.env; set +a; sudo -E /opt/install/scripts/setup-warp-access.sh; shred -u /tmp/warp-access.env 2>/dev/null || rm -f /tmp/warp-access.env",
    ]
  }
}

# Install WireGuard + wstunnel VPN
resource "null_resource" "install_wstunnel_wireguard" {
  count      = var.wstunnel_enabled ? 1 : 0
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
DOMAIN=$(printf '%s' '${base64encode(var.domain)}' | base64 -d)
WG_HOST=$(printf '%s' '${base64encode(var.wstunnel_domain != "" ? var.wstunnel_domain : "vpn.${var.domain}")}' | base64 -d)
WSTUNNEL_PREFIX=$(printf '%s' '${base64encode(var.wstunnel_prefix)}' | base64 -d)
WG_EASY_UI_PASSWORD=$(printf '%s' '${base64encode(nonsensitive(var.wg_easy_ui_password))}' | base64 -d)
EOF
    destination = "/tmp/wstunnel-wireguard.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/wstunnel-wireguard.env",
      "set -a; . /tmp/wstunnel-wireguard.env; set +a; sudo -E /opt/install/scripts/install-wstunnel-wireguard.sh; shred -u /tmp/wstunnel-wireguard.env 2>/dev/null || rm -f /tmp/wstunnel-wireguard.env",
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
    null_resource.install_wstunnel_wireguard,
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
      "set -a; . /tmp/proxy-finalize.env; set +a; sudo -E /opt/install/scripts/finalize-proxy.sh; shred -u /tmp/proxy-finalize.env 2>/dev/null || rm -f /tmp/proxy-finalize.env",
    ]
  }
}
