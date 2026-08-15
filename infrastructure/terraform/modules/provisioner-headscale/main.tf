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

# Install Headscale
resource "null_resource" "install_headscale" {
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
HEADSCALE_VERSION=$(printf '%s' '${base64encode(var.headscale_version)}' | base64 -d)
SERVER_URL=$(printf '%s' '${base64encode(var.server_url)}' | base64 -d)
BASE_DOMAIN=$(printf '%s' '${base64encode(var.base_domain)}' | base64 -d)
ENABLE_DERP=$(printf '%s' '${base64encode(var.derp_enabled ? "true" : "false")}' | base64 -d)
EOF
    destination = "/tmp/headscale.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/headscale.env; set +a; sudo /opt/install/scripts/install-headscale.sh; shred -u /tmp/headscale.env 2>/dev/null || rm -f /tmp/headscale.env",
    ]
  }
}

# Install Headplane UI (optional)
resource "null_resource" "install_headplane" {
  count      = var.ui_enabled ? 1 : 0
  depends_on = [null_resource.install_headscale]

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
HEADPLANE_VERSION=$(printf '%s' '${base64encode(var.ui_version)}' | base64 -d)
HEADSCALE_URL=$(printf '%s' '${base64encode(var.server_url)}' | base64 -d)
EOF
    destination = "/tmp/headplane.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/headplane.env; set +a; sudo /opt/install/scripts/install-headplane.sh; shred -u /tmp/headplane.env 2>/dev/null || rm -f /tmp/headplane.env",
    ]
  }
}

# Create initial users
resource "null_resource" "create_users" {
  depends_on = [null_resource.install_headscale]

  for_each = toset(var.initial_users)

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
HEADSCALE_USER=$(printf '%s' '${base64encode(each.value)}' | base64 -d)
EOF
    destination = "/tmp/headscale-user-${each.value}.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/headscale-user-${each.value}.env; set +a; sudo /opt/install/scripts/create-headscale-user.sh; shred -u /tmp/headscale-user-${each.value}.env 2>/dev/null || rm -f /tmp/headscale-user-${each.value}.env",
    ]
  }
}

# Finalize installation
resource "null_resource" "finalize_headscale" {
  depends_on = [
    null_resource.install_headscale,
    null_resource.install_headplane,
    null_resource.create_users,
  ]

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
EOF
    destination = "/tmp/headscale-finalize.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/headscale-finalize.env; set +a; sudo /opt/install/scripts/finalize-headscale.sh; shred -u /tmp/headscale-finalize.env 2>/dev/null || rm -f /tmp/headscale-finalize.env",
    ]
  }
}
