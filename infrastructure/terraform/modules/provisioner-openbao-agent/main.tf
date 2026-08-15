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
EOF
    destination = "/tmp/openbao-agent-configure.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -a; . /tmp/openbao-agent-configure.env; set +a; sudo /tmp/openbao-agent-scripts/configure-agent.sh; shred -u /tmp/openbao-agent-configure.env 2>/dev/null || rm -f /tmp/openbao-agent-configure.env",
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

  # Upload template files from the caller's template directory
  provisioner "file" {
    source      = "${path.module}/templates/"
    destination = "/tmp/openbao-agent-templates/"
  }

  # Move templates to agent config and append template stanzas to agent.hcl
  provisioner "remote-exec" {
    inline = [
      "sudo mkdir -p /etc/openbao-agent/templates /var/lib/openbao-agent/rendered",
      "sudo cp /tmp/openbao-agent-templates/*.tpl /etc/openbao-agent/templates/ 2>/dev/null || true",
      "sudo chown -R openbao-agent:openbao-agent /etc/openbao-agent/templates",
      # Append template stanzas from a generated config
      "sudo bash -c 'cat /tmp/openbao-agent-templates/templates.hcl >> /etc/openbao-agent/agent.hcl' 2>/dev/null || true",
      # Start the agent
      "sudo systemctl daemon-reload",
      "sudo systemctl enable --now openbao-agent",
      # Wait for initial template rendering
      "sleep 3",
      "sudo systemctl is-active openbao-agent && echo 'OpenBao Agent is running' || echo 'WARN: Agent may need time to connect'",
      # Cleanup
      "rm -rf /tmp/openbao-agent-scripts /tmp/openbao-agent-templates",
    ]
  }
}
