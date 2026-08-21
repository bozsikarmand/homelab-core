# Cloudflare Edge VM provisioner
# Installs only cloudflared on a dedicated VM.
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

# Install cloudflared
resource "null_resource" "install_cloudflared" {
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
    content     = var.cloudflare_tunnel_token
    destination = "/tmp/cf_tunnel_token.txt"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /tmp/cf_tunnel_token.txt",
      "sudo -E /opt/install/scripts/install-cloudflared.sh --token-file /tmp/cf_tunnel_token.txt",
    ]
  }
}
