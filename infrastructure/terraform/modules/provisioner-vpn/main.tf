# VPN VM provisioner
# Installs wstunnel + WireGuard Easy on a dedicated VM.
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

# Upload installation scripts
resource "null_resource" "upload_scripts" {
  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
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

# Install wstunnel + WireGuard Easy
resource "null_resource" "install_vpn" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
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
    destination = "/tmp/vpn.env"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/vpn.env",
      "set -a; . /tmp/vpn.env; set +a; sudo -E /opt/install/scripts/install-vpn.sh; shred -u /tmp/vpn.env 2>/dev/null || rm -f /tmp/vpn.env",
    ]
  }
}
