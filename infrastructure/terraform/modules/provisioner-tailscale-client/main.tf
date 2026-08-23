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
HEADSCALE_URL=$(printf '%s' '${base64encode(var.headscale_url)}' | base64 -d)
OPERATOR=$(printf '%s' '${base64encode(var.operator)}' | base64 -d)
TAGS=$(printf '%s' '${base64encode(local.tags_arg)}' | base64 -d)
ACCEPT_ROUTES=$(printf '%s' '${base64encode(var.accept_routes ? "true" : "false")}' | base64 -d)
ADVERTISE_ROUTES=$(printf '%s' '${base64encode(local.advertise_arg)}' | base64 -d)
VERSION=$(printf '%s' '${base64encode(var.tailscale_version)}' | base64 -d)
EOF
    destination = "/tmp/tailscale.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/tailscale.env; set +a; sudo /opt/install/scripts/install-tailscale.sh; shred -u /tmp/tailscale.env 2>/dev/null || rm -f /tmp/tailscale.env",
    ]
    environment = {
      AUTH_KEY_B64 = base64encode(var.auth_key)
    }
  }
}
