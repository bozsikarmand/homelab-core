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

# Upload scripts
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

# Install and register GitLab Runner
resource "null_resource" "install_gitlab_runner" {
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
GITLAB_URL='${replace(var.gitlab_url, "'", "'\\''")}'
RUNNER_TOKEN_B64='${base64encode(var.runner_token)}'
DESCRIPTION='${replace(var.runner_description, "'", "'\\''")}'
TAGS='${replace(var.runner_tags, "'", "'\\''")}'
DOCKER_IMAGE='${replace(var.docker_default_image, "'", "'\\''")}'
PODMAN_SOCKET='${replace(var.podman_socket_path, "'", "'\\''")}'
VERSION='${replace(var.runner_version, "'", "'\\''")}'
EOF
    destination = "/tmp/gitlab-runner.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/gitlab-runner.env; set +a; sudo /opt/install/scripts/install-runner.sh; shred -u /tmp/gitlab-runner.env 2>/dev/null || rm -f /tmp/gitlab-runner.env",
    ]
  }
}
