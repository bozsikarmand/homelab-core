terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
  }
}

# Provisioner module for Prometheus + Grafana + Alertmanager
#
# Uploads and executes the install script on the target VM via SSH.
# Follows the same pattern as provisioner-openbao, provisioner-keycloak, etc.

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

# Upload scripts and dashboard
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
    source      = "${local.script_dir}/install-prometheus.sh"
    destination = "/tmp/install-prometheus.sh"
  }

  provisioner "remote-exec" {
    inline = ["chmod +x /tmp/install-prometheus.sh"]
  }
}

# Upload dashboard if provided
resource "null_resource" "upload_dashboard" {
  count      = var.dashboard_json_path != "" ? 1 : 0
  depends_on = [null_resource.upload_scripts]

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
    source      = var.dashboard_json_path
    destination = "/tmp/homelab-dashboard.json"
  }
}

# Run install script
resource "null_resource" "install_prometheus" {
  depends_on = [null_resource.upload_scripts, null_resource.upload_dashboard]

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
PROMETHEUS_RETENTION=$(printf '%s' '${base64encode(var.prometheus_retention)}' | base64 -d)
GRAFANA_ADMIN_USER=$(printf '%s' '${base64encode(var.grafana_admin_user)}' | base64 -d)
ORCHESTRATOR_HOST=$(printf '%s' '${base64encode(var.orchestrator_host)}' | base64 -d)
DOMAIN=$(printf '%s' '${base64encode(var.domain)}' | base64 -d)
DASHBOARD_FILE=$(printf '%s' '${base64encode(var.dashboard_json_path != "" ? "/tmp/homelab-dashboard.json" : "")}' | base64 -d)
EOF
    destination = "/tmp/prometheus.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/prometheus.env; set +a; /tmp/install-prometheus.sh; shred -u /tmp/prometheus.env 2>/dev/null || rm -f /tmp/prometheus.env",
    ]
    environment = {
      GRAFANA_ADMIN_PASSWORD_B64 = base64encode(var.grafana_admin_password)
    }
  }
}
