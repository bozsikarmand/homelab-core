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
GITLAB_URL=$(printf '%s' '${base64encode(var.gitlab_url)}' | base64 -d)
RUNNER_TOKEN_B64='${base64encode(var.runner_token)}'
DESCRIPTION=$(printf '%s' '${base64encode(var.runner_description)}' | base64 -d)
TAGS=$(printf '%s' '${base64encode(var.runner_tags)}' | base64 -d)
DOCKER_IMAGE=$(printf '%s' '${base64encode(var.docker_default_image)}' | base64 -d)
PODMAN_SOCKET=$(printf '%s' '${base64encode(var.podman_socket_path)}' | base64 -d)
RUNNER_VERSION=$(printf '%s' '${base64encode(var.runner_version)}' | base64 -d)
RUN_UNTAGGED=${var.runner_run_untagged}
EOF
    destination = "/tmp/gitlab-runner.env"
  }

  provisioner "remote-exec" {
    # Pass the env file as an argument: sudo env_reset would otherwise drop
    # the exported values, and `;`-chaining would swallow the failure.
    # `&&`-chaining makes a non-zero exit fail the provisioner.
    inline = [
      "sudo /opt/install/scripts/install-runner.sh /tmp/gitlab-runner.env && { shred -u /tmp/gitlab-runner.env 2>/dev/null || rm -f /tmp/gitlab-runner.env; }",
    ]
  }
}
