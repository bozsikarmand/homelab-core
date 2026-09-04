# Infisical Provisioner Module
# Deploys Infisical secrets manager using rootless Podman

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
      "rm -rf /tmp/infisical-scripts && mkdir -p /tmp/infisical-scripts",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/infisical-scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/infisical-scripts/*.sh",
    ]
  }
}

# Deploy Infisical
resource "null_resource" "deploy_infisical" {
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
DOMAIN=$(printf '%s' '${base64encode(var.domain)}' | base64 -d)
SITE_URL=$(printf '%s' '${base64encode(var.site_url)}' | base64 -d)
EOF
    destination = "/tmp/infisical.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/infisical.env; set +a; sudo /tmp/infisical-scripts/install-infisical.sh; shred -u /tmp/infisical.env 2>/dev/null || rm -f /tmp/infisical.env",
    ]
  }
}

# Start Infisical services
resource "null_resource" "start_infisical" {
  depends_on = [null_resource.deploy_infisical]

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
      "cd /opt/infisical && /usr/bin/podman-compose --env-file .env up -d",
      "echo 'Waiting for services to start...'",
      "sleep 30",
      "/usr/bin/podman ps",
      "echo 'Infisical started successfully'",
    ]
  }
}
