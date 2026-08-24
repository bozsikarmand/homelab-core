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
  self_ip             = var.ssh_host
  scope               = "postgresql-ha"
  etcd_endpoints      = length(var.cluster_nodes) > 0 ? join(",", [for n in var.cluster_nodes : "${n}:2379"]) : "${local.self_ip}:2379"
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
      "echo 'Waiting for cloud-init to complete...'",
      "for i in $(seq 1 60); do if [ -f /var/lib/cloud/instance/boot-finished ]; then echo 'cloud-init finished'; exit 0; fi; echo \"waiting for cloud-init ($i/60)...\"; sleep 5; done; echo 'ERROR: cloud-init did not finish'; exit 1",
    ]
  }
}

# Upload installation/configuration scripts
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

# Install and configure PostgreSQL HA
resource "null_resource" "install_postgresql_ha" {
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
SCOPE=${base64encode(local.scope)}
ETCD_ENDPOINTS=${base64encode(local.etcd_endpoints)}
SELF_IP=${base64encode(local.self_ip)}
POSTGRES_VERSION=${base64encode(var.postgres_version)}
POSTGRES_DATA_DIR=${base64encode(var.postgres_data_dir)}
SUPERUSER_USERNAME=${base64encode(var.superuser_username)}
REPL_USERNAME=${base64encode(var.repl_username)}
ADMIN_USERNAME=${base64encode(var.admin_username)}
ADMIN_DATABASE=${base64encode(var.admin_database)}
LISTEN_ADDRESS=${base64encode(var.listen_address)}
EXTRA_DATABASES_B64='${base64encode(jsonencode(nonsensitive(var.extra_databases)))}'
EOF
    destination = "/tmp/postgresql-ha.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/postgresql-ha.env; set +a; sudo -E /opt/install/scripts/install-postgresql-ha.sh --superuser-password '${nonsensitive(var.superuser_password)}' --repl-password '${nonsensitive(var.repl_password)}' --admin-password '${nonsensitive(var.admin_password)}'; rc=$?; rm -f /tmp/postgresql-ha.env; exit $rc",
    ]
  }
}
