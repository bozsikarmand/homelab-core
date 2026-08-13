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
  tags_arg         = length(var.tags) > 0 ? join(",", var.tags) : ""
  advertise_arg    = length(var.advertise_routes) > 0 ? join(",", var.advertise_routes) : ""
}

# Wait for cloud-init to complete
resource "null_resource" "wait_for_cloud_init" {
  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "echo 'Waiting for cloud-init to complete...'",
      "sudo cloud-init status --wait || true",
      "echo 'Cloud-init finished'",
    ]
  }
}

# Upload install script
resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]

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
SSH_USER='${replace(var.ssh_user, "'", "'\\''")}'
EOF
    destination = "/tmp/ssh-user.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/ssh-user.env; set +a; sudo mkdir -p /opt/install/scripts",
      "sudo chown -R \"$SSH_USER\":\"$SSH_USER\" /opt/install",
      "rm -f /tmp/ssh-user.env",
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

# Install and configure Tailscale
resource "null_resource" "install_tailscale" {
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
HEADSCALE_URL='${replace(var.headscale_url, "'", "'\\''")}'
AUTH_KEY_B64='${base64encode(var.auth_key)}'
OPERATOR='${replace(var.operator, "'", "'\\''")}'
TAGS='${replace(local.tags_arg, "'", "'\\''")}'
ACCEPT_ROUTES='${replace(var.accept_routes ? "true" : "false", "'", "'\\''")}'
ADVERTISE_ROUTES='${replace(local.advertise_arg, "'", "'\\''")}'
VERSION='${replace(var.tailscale_version, "'", "'\\''")}'
EOF
    destination = "/tmp/tailscale.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/tailscale.env; set +a; sudo /opt/install/scripts/install-tailscale.sh; shred -u /tmp/tailscale.env 2>/dev/null || rm -f /tmp/tailscale.env",
    ]
  }
}
