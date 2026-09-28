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
  bastion_private_key = var.bastion_private_key_path != null ? file(var.bastion_private_key_path) : file(var.ssh_private_key_path)
}

# Wait for cloud-init to complete before running any provisioners
resource "null_resource" "wait_for_cloud_init" {
  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? file(local.bastion_private_key) : null
  }

  provisioner "remote-exec" {
    inline = [
      "echo 'Waiting for cloud-init and RHCK kernel...'",
      "for i in $(seq 1 120); do",
      "  if [ -f /var/lib/cloud/instance/boot-finished ]; then",
      "    kernel=$(uname -r)",
      "    case \"$kernel\" in *uek*) echo \"waiting for RHCK kernel ($kernel)...\" ;; *) echo \"cloud-init finished, kernel=$kernel\"; exit 0 ;; esac",
      "  fi",
      "  echo \"waiting for cloud-init ($i/120)...\"",
      "  sleep 5",
      "done",
      "echo 'ERROR: cloud-init did not finish or VM is still on UEK kernel'",
      "exit 1",
    ]
  }
}

resource "null_resource" "upload_scripts" {
  depends_on = [null_resource.wait_for_cloud_init]
  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? local.bastion_private_key : null
  }

  provisioner "remote-exec" {
    inline = [
      "sudo mkdir -p /opt/install/scripts",
      # Pre-create the manifests dir: the file provisioner copies a dir's
      # CONTENTS into the destination and cannot create a missing leaf dir
      # (2026-09-29: /opt/install/manifests became a regular file and the
      # falco apply failed with "not a directory").
      "sudo mkdir -p /opt/install/manifests",
      "sudo chown -R $(id -un):$(id -un) /opt/install",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/opt/install/scripts"
  }

  provisioner "file" {
    source      = "${path.module}/manifests/"
    destination = "/opt/install/manifests"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /opt/install/scripts/*.sh",
    ]
  }
}

resource "null_resource" "install_argocd" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port
    timeout     = "45m"

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? local.bastion_private_key : null
  }

  provisioner "file" {
    content     = <<-EOF
ARGOCD_ADMIN_PASSWORD_B64='${base64encode(nonsensitive(var.argocd_admin_password))}'
EOF
    destination = "/tmp/argocd.env"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -E ENV_FILE=/tmp/argocd.env /opt/install/scripts/install-argocd.sh; rc=$?; rm -f /tmp/argocd.env; exit $rc",
    ]
  }
}
