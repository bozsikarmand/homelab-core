# OpenBao Provisioner Module
# Deploys OpenBao secrets manager via rootless Podman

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
  cluster_addr       = var.cluster_addr != "" ? var.cluster_addr : replace(var.api_addr, ":8200", ":8201")
  admin_password_b64 = var.admin_password != "" ? base64encode(nonsensitive(var.admin_password)) : ""
  bastion_key_path   = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
}

# Wait for cloud-init to complete
resource "null_resource" "wait_for_cloud_init" {
  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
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
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "remote-exec" {
    inline = [
      "rm -rf /tmp/openbao-scripts && mkdir -p /tmp/openbao-scripts",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/openbao-scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/openbao-scripts/*.sh",
    ]
  }
}

# Install OpenBao (rootless podman - no sudo needed)
resource "null_resource" "install_openbao" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = <<-EOF
VERSION=$(printf '%s' '${base64encode(var.openbao_version)}' | base64 -d)
API_ADDR=$(printf '%s' '${base64encode(var.api_addr)}' | base64 -d)
CLUSTER_ADDR=$(printf '%s' '${base64encode(local.cluster_addr)}' | base64 -d)
STORAGE=$(printf '%s' '${base64encode(var.storage_backend)}' | base64 -d)
ENABLE_UI=$(printf '%s' '${base64encode(var.enable_ui ? "true" : "false")}' | base64 -d)
EOF
    destination = "/tmp/openbao.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/openbao.env; set +a; /tmp/openbao-scripts/install-openbao.sh; shred -u /tmp/openbao.env 2>/dev/null || rm -f /tmp/openbao.env",
    ]
  }
}

# Initialize and configure OpenBao
resource "null_resource" "configure_openbao" {
  depends_on = [null_resource.install_openbao]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = var.ssh_user
    private_key         = file(var.ssh_private_key_path)
    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_key_path) : null
  }

  provisioner "file" {
    content     = <<-EOF
KV_PATH=$(printf '%s' '${base64encode(var.kv_mount_path)}' | base64 -d)
APPROLE_NAME=$(printf '%s' '${base64encode(var.approle_name)}' | base64 -d)
OPENBAO_HOST=$(printf '%s' '${base64encode(var.ssh_host)}' | base64 -d)
ENABLE_TLS=$(printf '%s' '${base64encode(var.enable_tls ? "true" : "false")}' | base64 -d)
ENABLE_DATABASE_ENGINE=$(printf '%s' '${base64encode(var.enable_database_engine ? "true" : "false")}' | base64 -d)
ENABLE_AUDIT_LOG=$(printf '%s' '${base64encode(var.enable_audit_log ? "true" : "false")}' | base64 -d)
SHAMIR_SHARES=$(printf '%s' '${base64encode(tostring(var.shamir_shares))}' | base64 -d)
SHAMIR_THRESHOLD=$(printf '%s' '${base64encode(tostring(var.shamir_threshold))}' | base64 -d)
OPENBAO_VERSION=$(printf '%s' '${base64encode(var.openbao_version)}' | base64 -d)
ADMIN_PASSWORD_B64='${local.admin_password_b64}'
ALLOWED_IPS=$(printf '%s' '${base64encode(var.allowed_ips)}' | base64 -d)
EOF
    destination = "/tmp/openbao-configure.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/openbao-configure.env; set +a; /tmp/openbao-scripts/configure-openbao.sh; shred -u /tmp/openbao-configure.env 2>/dev/null || rm -f /tmp/openbao-configure.env",
    ]
  }
}
