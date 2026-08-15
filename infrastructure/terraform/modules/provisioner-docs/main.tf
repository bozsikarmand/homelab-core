terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
  }
}

# Provisioner for documentation site (VitePress + nginx)

resource "null_resource" "upload_scripts" {
  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = "deploy"
    private_key         = file(var.ssh_private_key_path)
    timeout             = "5m"
    bastion_host        = var.bastion_host != "" ? replace(var.bastion_host, "/.*@/", "") : null
    bastion_user        = var.bastion_host != "" ? var.bastion_user : null
    bastion_private_key = var.bastion_private_key_path != "" ? file(var.bastion_private_key_path) : null
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/docs-scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/docs-scripts/*.sh",
    ]
  }
}

resource "null_resource" "wait_for_cloud_init" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = "deploy"
    private_key         = file(var.ssh_private_key_path)
    timeout             = "10m"
    bastion_host        = var.bastion_host != "" ? replace(var.bastion_host, "/.*@/", "") : null
    bastion_user        = var.bastion_host != "" ? var.bastion_user : null
    bastion_private_key = var.bastion_private_key_path != "" ? file(var.bastion_private_key_path) : null
  }

  provisioner "remote-exec" {
    inline = [
      "echo 'Waiting for cloud-init to complete...'",
      "while [ ! -f /var/lib/cloud/instance/boot-finished ]; do printf '.'; sleep 1; done",
      "echo ''",
      "echo 'Cloud-init complete!'",
    ]
  }
}

resource "null_resource" "install_docs" {
  depends_on = [null_resource.wait_for_cloud_init]

  connection {
    type                = "ssh"
    host                = var.ssh_host
    user                = "deploy"
    private_key         = file(var.ssh_private_key_path)
    timeout             = "10m"
    bastion_host        = var.bastion_host != "" ? replace(var.bastion_host, "/.*@/", "") : null
    bastion_user        = var.bastion_host != "" ? var.bastion_user : null
    bastion_private_key = var.bastion_private_key_path != "" ? file(var.bastion_private_key_path) : null
  }

  provisioner "file" {
    content     = <<-EOF
DOCS_REPO_URL=$(printf '%s' '${base64encode(var.docs_repo_url)}' | base64 -d)
DOCS_BRANCH=$(printf '%s' '${base64encode(var.docs_branch)}' | base64 -d)
NODE_VERSION=$(printf '%s' '${base64encode(var.node_version)}' | base64 -d)
DOCS_DOMAIN=$(printf '%s' '${base64encode(var.docs_domain)}' | base64 -d)
EOF
    destination = "/tmp/docs.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/docs.env; set +a; sudo /tmp/docs-scripts/install-docs.sh; shred -u /tmp/docs.env 2>/dev/null || rm -f /tmp/docs.env",
    ]
  }
}
