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
  is_bootstrap_node   = var.node_index == 0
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

resource "null_resource" "install_redis_cluster" {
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
NODE_NAME=${base64encode(var.node_name)}
NODE_INDEX=${base64encode(var.node_index)}
SELF_IP=${base64encode(var.ssh_host)}
MASTER_PORT=${base64encode(var.master_port)}
REPLICA_PORT=${base64encode(var.replica_port)}
BUS_OFFSET=${base64encode(var.cluster_bus_port_offset)}
CLUSTER_NODES=${base64encode(jsonencode(var.cluster_nodes))}
IS_BOOTSTRAP=${base64encode(local.is_bootstrap_node ? "1" : "0")}
EOF
    destination = "/tmp/redis-cluster.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/redis-cluster.env; set +a; sudo /opt/install/scripts/install-redis-cluster.sh; rc=$?; rm -f /tmp/redis-cluster.env; exit $rc",
    ]
    environment = {
      REDIS_PASSWORD_B64 = base64encode(var.redis_password)
    }
  }
}
