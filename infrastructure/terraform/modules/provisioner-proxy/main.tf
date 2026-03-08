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

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_origin_cert.pem /tmp/cf_origin_key.pem",
      var.cloudflare_origin_cert != "" && var.cloudflare_origin_key != "" ? (
        "sudo /opt/install/scripts/install-traefik.sh --version '${var.traefik_version}' --config-dir '${var.traefik_config_dir}' --domain '${var.domain}' ${var.warp_access_enabled ? "" : "--cloudflare-only"} --cf-origin-cert-file /tmp/cf_origin_cert.pem --cf-origin-key-file /tmp/cf_origin_key.pem ${var.http_provider_url != "" ? "--http-provider-url '${var.http_provider_url}'" : ""}"
      ) : (
        "sudo /opt/install/scripts/install-traefik.sh --version '${var.traefik_version}' --config-dir '${var.traefik_config_dir}' --domain '${var.domain}' ${var.warp_access_enabled ? "" : "--cloudflare-only"} ${var.http_provider_url != "" ? "--http-provider-url '${var.http_provider_url}'" : ""}"
      ),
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

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_tunnel_token.txt",
      "sudo /opt/install/scripts/install-cloudflared.sh --token-file /tmp/cf_tunnel_token.txt",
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

  provisioner "remote-exec" {
    inline = [
      "sudo /opt/install/scripts/setup-warp-access.sh '${var.ssh_host}'",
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

  provisioner "remote-exec" {
    inline = [
      "sudo /opt/install/scripts/finalize-proxy.sh",
    ]
  }
}
