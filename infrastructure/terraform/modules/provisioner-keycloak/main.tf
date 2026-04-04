# Keycloak Provisioner Module
# Deploys Keycloak IdP using rootless Podman

terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.0"
    }
  }
}

locals {
  bastion_key_path = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
}

# Generate passwords if not provided
resource "random_password" "admin_password" {
  count   = var.admin_password == "" ? 1 : 0
  length  = 24
  special = true
}

resource "random_password" "db_password" {
  count   = var.db_password == "" ? 1 : 0
  length  = 24
  special = false
}

locals {
  admin_password = var.admin_password != "" ? var.admin_password : random_password.admin_password[0].result
  db_password    = var.db_password != "" ? var.db_password : random_password.db_password[0].result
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
      "rm -rf /tmp/keycloak-scripts && mkdir -p /tmp/keycloak-scripts",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/keycloak-scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/keycloak-scripts/*.sh",
    ]
  }
}

# Deploy Keycloak
resource "null_resource" "deploy_keycloak" {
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
      "sudo /tmp/keycloak-scripts/install-keycloak.sh --domain '${var.domain}' --admin-user '${var.admin_user}' --admin-password '${local.admin_password}' --db-password '${local.db_password}' --version '${var.keycloak_version}'",
    ]
  }
}

# Start Keycloak services
resource "null_resource" "start_keycloak" {
  depends_on = [null_resource.deploy_keycloak]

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
      "cd /opt/keycloak && /usr/bin/podman-compose --env-file .env up -d",
      "echo 'Waiting for Keycloak to start...'",
      "sleep 60",
      "/usr/bin/podman ps",
      "echo 'Keycloak started successfully'",
    ]
  }
}

# Configure realm and client (optional)
resource "null_resource" "configure_keycloak" {
  count      = var.realm_name != "" ? 1 : 0
  depends_on = [null_resource.start_keycloak]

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
      "/tmp/keycloak-scripts/configure-keycloak.sh --realm '${var.realm_name}' --client-id '${var.client_id}' --redirect-uris '${join(",", var.client_redirect_uris)}' --admin-user '${var.admin_user}' --admin-password '${local.admin_password}'${var.orchestrator_url != "" ? " --orchestrator-url '${var.orchestrator_url}'" : ""}",
    ]
  }
}
