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

# Registry TLS material (issued by deploy-from-bootstrap BEFORE this apply:
# the install provisions nginx with these paths, so the certs must be on the
# VM before gitlab starts — generated bootstrap-side, signed by step-ca)
resource "null_resource" "upload_registry_certs" {
  count      = var.registry_certs_dir != "" ? 1 : 0
  depends_on = [null_resource.upload_scripts]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    port                = var.ssh_port
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(coalesce(var.bastion_private_key_path, var.ssh_private_key_path)) : null
    timeout             = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo mkdir -p /opt/gitlab-ce/config/registry-certs",
      "sudo chown -R $(whoami):$(whoami) /opt/gitlab-ce/config",
    ]
  }

  provisioner "file" {
    source      = "${var.registry_certs_dir}/"
    destination = "/opt/gitlab-ce/config/registry-certs"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod 600 /opt/gitlab-ce/config/registry-certs/*",
    ]
  }
}

# Install GitLab CE
resource "null_resource" "install_gitlab_ce" {
  depends_on = [null_resource.upload_scripts, null_resource.upload_registry_certs]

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
REGISTRY_DOMAIN=$(printf '%s' '${base64encode(var.registry_domain)}' | base64 -d)
ADMIN_PASSWORD_B64='${base64encode(nonsensitive(var.admin_password))}'
ADMIN_PASSWORD_FILE=$(printf '%s' '${base64encode(var.admin_password_file)}' | base64 -d)
ADMIN_EMAIL=$(printf '%s' '${base64encode(var.admin_email)}' | base64 -d)
VERSION=$(printf '%s' '${base64encode(var.gitlab_version)}' | base64 -d)
SSH_PORT=$(printf '%s' '${base64encode(var.ssh_shell_port)}' | base64 -d)
WEB_PORT=$(printf '%s' '${base64encode(var.web_host_port)}' | base64 -d)
REGISTRY_PORT=$(printf '%s' '${base64encode(var.registry_host_port)}' | base64 -d)
KEYCLOAK_ISSUER_URL=$(printf '%s' '${base64encode(var.keycloak_issuer_url)}' | base64 -d)
KEYCLOAK_CLIENT_ID=$(printf '%s' '${base64encode(var.keycloak_client_id)}' | base64 -d)
KEYCLOAK_CLIENT_SECRET_B64='${base64encode(nonsensitive(var.keycloak_client_secret))}'
KEYCLOAK_CLIENT_SECRET_FILE=$(printf '%s' '${base64encode(var.keycloak_client_secret_file)}' | base64 -d)
ENABLE_SMTP=$(printf '%s' '${base64encode(var.smtp_host != "" ? "true" : "false")}' | base64 -d)
SMTP_HOST=$(printf '%s' '${base64encode(var.smtp_host)}' | base64 -d)
SMTP_PORT=$(printf '%s' '${base64encode(var.smtp_port)}' | base64 -d)
SMTP_USER=$(printf '%s' '${base64encode(var.smtp_user)}' | base64 -d)
SMTP_PASSWORD_B64='${base64encode(nonsensitive(var.smtp_password))}'
SMTP_DOMAIN=$(printf '%s' '${base64encode(var.smtp_domain)}' | base64 -d)
BACKUP_RETENTION_DAYS=$(printf '%s' '${base64encode(var.backup_retention_days)}' | base64 -d)
RESTIC_REPOSITORY=$(printf '%s' '${base64encode(var.restic_repository)}' | base64 -d)
RESTIC_PASSWORD_B64='${base64encode(nonsensitive(var.restic_password))}'
RESTIC_AWS_ACCESS_KEY_ID_B64='${base64encode(var.restic_aws_access_key_id)}'
RESTIC_AWS_SECRET_ACCESS_KEY_B64='${base64encode(nonsensitive(var.restic_aws_secret_access_key))}'
EOF
    destination = "/tmp/gitlab-ce.env"
  }

  provisioner "remote-exec" {
    inline = [
      # -E is REQUIRED: sudo's env_reset would drop ADMIN_PASSWORD_B64 and
      # the other sourced env vars, and the installer would see an empty
      # environment ("admin password is required"). The keycloak module
      # already runs with sudo -E for the same reason.
      # Also propagate the installer's exit code: the trailing cleanup must
      # not mask a failure as success.
      "set -a; . /tmp/gitlab-ce.env; set +a; sudo -E /opt/install/scripts/install-gitlab-ce.sh; rc=$?; shred -u /tmp/gitlab-ce.env 2>/dev/null || rm -f /tmp/gitlab-ce.env; exit $rc",
    ]
  }
}
