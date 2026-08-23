terraform {
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

locals {
  bastion_private_key = var.bastion_private_key_path != null ? file(var.bastion_private_key_path) : file(var.ssh_private_key_path)
}

resource "null_resource" "upload_scripts" {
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
      "sudo chown -R ${var.ssh_user}:${var.ssh_user} /opt/install",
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

resource "null_resource" "install_powerdns" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type        = "ssh"
    host        = var.ssh_host
    user        = var.ssh_user
    private_key = file(var.ssh_private_key_path)
    port        = var.ssh_port
    timeout     = "30m"

    bastion_host        = var.bastion_host
    bastion_user        = var.bastion_user
    bastion_private_key = var.bastion_host != null ? local.bastion_private_key : null
  }

  provisioner "file" {
    content     = <<-EOF
DB_HOST=${base64encode(var.db_host)}
DB_PORT=${base64encode(var.db_port)}
DB_NAME=${base64encode(var.db_name)}
DB_USERNAME=${base64encode(var.db_username)}
EOF
    destination = "/tmp/powerdns.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/powerdns.env; set +a; sudo /opt/install/scripts/install-powerdns.sh; rc=$?; rm -f /tmp/powerdns.env; exit $rc",
    ]
    environment = {
      DB_PASSWORD_B64 = base64encode(var.db_password)
      API_KEY_B64     = base64encode(var.api_key)
    }
  }
}
