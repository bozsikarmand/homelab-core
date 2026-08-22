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
  vm_ip = replace(var.vm_ip, "/\\/.*/", "")

  templates_hcl = length(var.template_configs) > 0 ? join("\n", [
    for i, cfg in var.template_configs : <<-HCL

template {
  source      = "/etc/openbao-agent/templates/template-${i}.tpl"
  destination = "${cfg.destination}"%{if cfg.command != ""}
  command     = "${cfg.command}"%{endif}
}
HCL
  ]) : ""

  ssh_connection = merge(
    {
      type        = "ssh"
      user        = var.ssh_user
      host        = local.vm_ip
      private_key = file(var.ssh_private_key_path)
      timeout     = "2m"
    },
    var.ssh_jump_host != "" ? {
      bastion_host        = var.ssh_jump_host
      bastion_user        = "root"
      bastion_private_key = var.ssh_bastion_key_path != "" ? file(var.ssh_bastion_key_path) : null
    } : {}
  )
}

# Upload install and configure scripts
resource "null_resource" "upload_scripts" {
  connection {
    type        = local.ssh_connection.type
    user        = local.ssh_connection.user
    host        = local.ssh_connection.host
    private_key = local.ssh_connection.private_key
    timeout     = local.ssh_connection.timeout

    bastion_host        = lookup(local.ssh_connection, "bastion_host", null)
    bastion_user        = lookup(local.ssh_connection, "bastion_user", null)
    bastion_private_key = lookup(local.ssh_connection, "bastion_private_key", null)
  }

  provisioner "remote-exec" {
    inline = ["mkdir -p /tmp/openbao-agent-scripts"]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/openbao-agent-scripts/"
  }

  provisioner "remote-exec" {
    inline = ["chmod +x /tmp/openbao-agent-scripts/*.sh"]
  }
}

# Install OpenBao Agent binary
resource "null_resource" "install_agent" {
  depends_on = [null_resource.upload_scripts]

  connection {
    type        = local.ssh_connection.type
    user        = local.ssh_connection.user
    host        = local.ssh_connection.host
    private_key = local.ssh_connection.private_key
    timeout     = local.ssh_connection.timeout

    bastion_host        = lookup(local.ssh_connection, "bastion_host", null)
    bastion_user        = lookup(local.ssh_connection, "bastion_user", null)
    bastion_private_key = lookup(local.ssh_connection, "bastion_private_key", null)
  }

  provisioner "file" {
    content     = <<-EOF
OPENBAO_VERSION=$(printf '%s' '${base64encode(var.openbao_version)}' | base64 -d)
EOF
    destination = "/tmp/openbao-agent.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/openbao-agent.env; set +a; sudo /tmp/openbao-agent-scripts/install-agent.sh; shred -u /tmp/openbao-agent.env 2>/dev/null || rm -f /tmp/openbao-agent.env",
    ]
  }
}

# Configure Agent with AppRole credentials
resource "null_resource" "configure_agent" {
  depends_on = [null_resource.install_agent]

  connection {
    type        = local.ssh_connection.type
    user        = local.ssh_connection.user
    host        = local.ssh_connection.host
    private_key = local.ssh_connection.private_key
    timeout     = local.ssh_connection.timeout

    bastion_host        = lookup(local.ssh_connection, "bastion_host", null)
    bastion_user        = lookup(local.ssh_connection, "bastion_user", null)
    bastion_private_key = lookup(local.ssh_connection, "bastion_private_key", null)
  }

  provisioner "file" {
    content     = <<-EOF
OPENBAO_ADDR=$(printf '%s' '${base64encode(var.openbao_addr)}' | base64 -d)
ROLE_ID_B64='${base64encode(var.role_id)}'
SECRET_ID_B64='${base64encode(var.secret_id)}'
SKIP_TLS_VERIFY=$(printf '%s' '${base64encode(var.skip_tls_verify ? "true" : "false")}' | base64 -d)
SERVICE_ID='${base64encode(var.service_id)}'
EOF
    destination = "/tmp/openbao-agent-configure.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/openbao-agent-configure.env; set +a; export SERVICE_ID=$(printf '%s' \"$SERVICE_ID\" | base64 -d); sudo -E /tmp/openbao-agent-scripts/configure-agent.sh; shred -u /tmp/openbao-agent-configure.env 2>/dev/null || rm -f /tmp/openbao-agent-configure.env",
    ]
  }
}

# Upload and register template files, then start the agent
resource "null_resource" "templates_and_start" {
  depends_on = [null_resource.configure_agent]

  connection {
    type        = local.ssh_connection.type
    user        = local.ssh_connection.user
    host        = local.ssh_connection.host
    private_key = local.ssh_connection.private_key
    timeout     = local.ssh_connection.timeout

    bastion_host        = lookup(local.ssh_connection, "bastion_host", null)
    bastion_user        = lookup(local.ssh_connection, "bastion_user", null)
    bastion_private_key = lookup(local.ssh_connection, "bastion_private_key", null)
  }

  # Upload generated template files and register them in agent.hcl
  provisioner "remote-exec" {
    inline = concat(
      [
        "sudo mkdir -p /etc/openbao-agent/templates /var/lib/openbao-agent/rendered",
      ],
      [
        for i, cfg in var.template_configs : <<-EOF
sudo tee /etc/openbao-agent/templates/template-${i}.tpl > /dev/null <<'TPL'
${cfg.source}
TPL
EOF
      ],
      [
        "sudo tee -a /etc/openbao-agent/agent.hcl > /dev/null <<'HCL'\n${local.templates_hcl}\nHCL",
        "sudo chown -R openbao-agent:openbao-agent /etc/openbao-agent/templates",
        # Start the agent
        "sudo systemctl daemon-reload",
        "sudo systemctl enable --now openbao-agent",
        # Wait for initial template rendering
        "sleep 3",
        "sudo systemctl is-active openbao-agent && echo 'OpenBao Agent is running' || echo 'WARN: Agent may need time to connect'",
        # Cleanup
        "rm -rf /tmp/openbao-agent-scripts /tmp/openbao-agent-templates",
      ]
    )
  }
}


