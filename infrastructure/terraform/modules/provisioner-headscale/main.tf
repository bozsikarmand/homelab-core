terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

# Upload installation scripts
resource "null_resource" "upload_scripts" {
  connection {
    type  = "ssh"
    host  = var.ssh_host
    user  = var.ssh_user
    agent = true
    port  = var.ssh_port

    bastion_host = var.bastion_host
    bastion_user = var.bastion_user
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

# Install Headscale
resource "null_resource" "install_headscale" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type  = "ssh"
    host  = var.ssh_host
    user  = var.ssh_user
    agent = true
    port  = var.ssh_port

    bastion_host = var.bastion_host
    bastion_user = var.bastion_user
  }

  provisioner "remote-exec" {
    inline = [
      "sudo /opt/install/scripts/install-headscale.sh --version '${var.headscale_version}' --server-url '${var.server_url}' --base-domain '${var.base_domain}' ${var.derp_enabled ? "--enable-derp" : ""}",
    ]
  }
}

# Install Headplane UI (optional)
resource "null_resource" "install_headplane" {
  count      = var.ui_enabled ? 1 : 0
  depends_on = [null_resource.install_headscale]

  connection {
    type  = "ssh"
    host  = var.ssh_host
    user  = var.ssh_user
    agent = true
    port  = var.ssh_port

    bastion_host = var.bastion_host
    bastion_user = var.bastion_user
  }

  provisioner "remote-exec" {
    inline = [
      "sudo /opt/install/scripts/install-headplane.sh --version '${var.ui_version}'",
    ]
  }
}

# Create initial users
resource "null_resource" "create_users" {
  depends_on = [null_resource.install_headscale]

  for_each = toset(var.initial_users)

  connection {
    type  = "ssh"
    host  = var.ssh_host
    user  = var.ssh_user
    agent = true
    port  = var.ssh_port

    bastion_host = var.bastion_host
    bastion_user = var.bastion_user
  }

  provisioner "remote-exec" {
    inline = [
      "sudo /usr/local/bin/headscale users create '${each.value}' || echo 'User ${each.value} may already exist'",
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
    type  = "ssh"
    host  = var.ssh_host
    user  = var.ssh_user
    agent = true
    port  = var.ssh_port

    bastion_host = var.bastion_host
    bastion_user = var.bastion_user
  }

  provisioner "remote-exec" {
    inline = [
      "sudo /opt/install/scripts/finalize-headscale.sh",
    ]
  }
}
