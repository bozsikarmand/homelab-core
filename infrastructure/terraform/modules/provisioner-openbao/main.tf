# OpenBao Provisioner Module
# Deploys OpenBao secrets manager via rootless Podman

terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

locals {
  cluster_addr        = var.cluster_addr != "" ? var.cluster_addr : replace(var.api_addr, ":8200", ":8201")
  admin_password_b64  = var.admin_password != "" ? base64encode(var.admin_password) : ""
  bastion_key_path    = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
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

  provisioner "remote-exec" {
    inline = [
      "/tmp/openbao-scripts/install-openbao.sh --version '${var.openbao_version}' --api-addr '${var.api_addr}' --cluster-addr '${local.cluster_addr}' --storage '${var.storage_backend}' --ui '${var.enable_ui}'",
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

  provisioner "remote-exec" {
    inline = [
      "/tmp/openbao-scripts/configure-openbao.sh --kv-path '${var.kv_mount_path}' --approle-name '${var.approle_name}' --openbao-host '${var.ssh_host}' --enable-tls '${var.enable_tls}' --enable-database-engine '${var.enable_database_engine}' --enable-audit-log '${var.enable_audit_log}' --shamir-shares '${var.shamir_shares}' --shamir-threshold '${var.shamir_threshold}' --openbao-version '${var.openbao_version}' ${local.admin_password_b64 != "" ? "--admin-password-b64 '${local.admin_password_b64}'" : ""} ${var.allowed_ips != "" ? "--allowed-ips '${var.allowed_ips}'" : ""}",
    ]
  }
}
