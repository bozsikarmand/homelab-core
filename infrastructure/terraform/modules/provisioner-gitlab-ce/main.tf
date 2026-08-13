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

# Install GitLab CE
resource "null_resource" "install_gitlab_ce" {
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
DOMAIN='${replace(var.domain, "'", "'\\''")}'
REGISTRY_DOMAIN='${replace(var.registry_domain, "'", "'\\''")}'
ADMIN_PASSWORD_B64='${base64encode(var.admin_password)}'
ADMIN_EMAIL='${replace(var.admin_email, "'", "'\\''")}'
VERSION='${replace(var.gitlab_version, "'", "'\\''")}'
SSH_PORT='${replace(var.ssh_shell_port, "'", "'\\''")}'
WEB_PORT='${replace(var.web_host_port, "'", "'\\''")}'
REGISTRY_PORT='${replace(var.registry_host_port, "'", "'\\''")}'
ENABLE_KEYCLOAK='${replace(var.enable_keycloak_oidc && var.keycloak_client_secret != "" ? "true" : "false", "'", "'\\''")}'
KEYCLOAK_ISSUER_URL='${replace(var.keycloak_issuer_url, "'", "'\\''")}'
KEYCLOAK_CLIENT_ID='${replace(var.keycloak_client_id, "'", "'\\''")}'
KEYCLOAK_CLIENT_SECRET_B64='${base64encode(var.keycloak_client_secret)}'
ENABLE_SMTP='${replace(var.smtp_host != "" ? "true" : "false", "'", "'\\''")}'
SMTP_HOST='${replace(var.smtp_host, "'", "'\\''")}'
SMTP_PORT='${replace(var.smtp_port, "'", "'\\''")}'
SMTP_USER='${replace(var.smtp_user, "'", "'\\''")}'
SMTP_PASSWORD_B64='${base64encode(var.smtp_password)}'
SMTP_DOMAIN='${replace(var.smtp_domain, "'", "'\\''")}'
BACKUP_RETENTION_DAYS='${replace(var.backup_retention_days, "'", "'\\''")}'
RESTIC_REPOSITORY='${replace(var.restic_repository, "'", "'\\''")}'
RESTIC_PASSWORD_B64='${base64encode(var.restic_password)}'
RESTIC_AWS_ACCESS_KEY_ID_B64='${base64encode(var.restic_aws_access_key_id)}'
RESTIC_AWS_SECRET_ACCESS_KEY_B64='${base64encode(var.restic_aws_secret_access_key)}'
EOF
    destination = "/tmp/gitlab-ce.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/gitlab-ce.env; set +a; sudo /opt/install/scripts/install-gitlab-ce.sh; shred -u /tmp/gitlab-ce.env 2>/dev/null || rm -f /tmp/gitlab-ce.env",
    ]
  }
}
