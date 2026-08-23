terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
  }
}

# Provisioner module for MongoDB
#
# Uploads and executes the install script on the target VM via SSH.
# Follows the same pattern as provisioner-prometheus, provisioner-openbao, etc.

locals {
  ssh_user   = "deploy"
  script_dir = "${path.module}/scripts"
  bastion_config = var.bastion_host != "" ? {
    host        = var.bastion_host
    user        = var.bastion_user
    private_key = var.bastion_private_key_path != "" ? file(var.bastion_private_key_path) : ""
  } : null
}

# Wait for cloud-init to finish
resource "null_resource" "wait_for_cloud_init" {
  depends_on = [var.depends_on_resource]

  connection {
    type        = "ssh"
    user        = local.ssh_user
    private_key = file(var.ssh_private_key_path)
    host        = var.vm_ip
    timeout     = "5m"

    bastion_host        = local.bastion_config != null ? local.bastion_config.host : null
    bastion_user        = local.bastion_config != null ? local.bastion_config.user : null
    bastion_private_key = local.bastion_config != null ? local.bastion_config.private_key : null
  }

  provisioner "remote-exec" {
    inline = [
      "echo 'Waiting for cloud-init to complete...'",
      "while [ ! -f /var/lib/cloud/instance/boot-finished ]; do printf '.'; sleep 0.3; done",
      "echo 'Cloud-init complete!'",
    ]
  }
}

# Upload install script
resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]

  connection {
    type        = "ssh"
    user        = local.ssh_user
    private_key = file(var.ssh_private_key_path)
    host        = var.vm_ip
    timeout     = "2m"

    bastion_host        = local.bastion_config != null ? local.bastion_config.host : null
    bastion_user        = local.bastion_config != null ? local.bastion_config.user : null
    bastion_private_key = local.bastion_config != null ? local.bastion_config.private_key : null
  }

  provisioner "file" {
    source      = "${local.script_dir}/install-mongodb.sh"
    destination = "/tmp/install-mongodb.sh"
  }

  provisioner "remote-exec" {
    inline = ["chmod +x /tmp/install-mongodb.sh"]
  }
}

# Run install script
resource "null_resource" "install_mongodb" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type        = "ssh"
    user        = local.ssh_user
    private_key = file(var.ssh_private_key_path)
    host        = var.vm_ip
    timeout     = "10m"

    bastion_host        = local.bastion_config != null ? local.bastion_config.host : null
    bastion_user        = local.bastion_config != null ? local.bastion_config.user : null
    bastion_private_key = local.bastion_config != null ? local.bastion_config.private_key : null
  }

  provisioner "file" {
    content     = <<-EOF
MONGODB_VERSION=$(printf '%s' '${base64encode(var.mongodb_version)}' | base64 -d)
EOF
    destination = "/tmp/mongodb.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/mongodb.env; set +a; /tmp/install-mongodb.sh; shred -u /tmp/mongodb.env 2>/dev/null || rm -f /tmp/mongodb.env",
    ]
    environment = {
      ROOT_PASSWORD_B64 = base64encode(var.root_password)
    }
  }
}
