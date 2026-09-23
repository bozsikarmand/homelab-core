# Keycloak Provisioner Module
# Deploys Keycloak IdP using rootless Podman

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.0"
    }
  }
}

locals {
  bastion_key_path = coalesce(var.bastion_private_key_path, var.ssh_private_key_path)
}

# Generate passwords if not provided
resource "random_password" "admin_password" {
  count  = var.admin_password == "" ? 1 : 0
  length = 24
  # NO special chars: the password flows into an unquoted .env line and
  # compose env (a '$' in it would be expanded/corrupted and the bootstrap
  # admin password would never match the terraform output — every kcadm
  # login fails with invalid_user_credentials). 24 alnum chars ≈ 143 bits.
  special = false
}

resource "random_password" "db_password" {
  count   = var.db_password == "" ? 1 : 0
  length  = 24
  special = false
}

locals {
  admin_password = var.admin_password != "" ? var.admin_password : random_password.admin_password[0].result
  db_password    = var.db_password != "" ? var.db_password : random_password.db_password[0].result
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
      "rm -rf /tmp/keycloak-scripts && mkdir -p /tmp/keycloak-scripts",
    ]
  }

  provisioner "file" {
    source      = "${path.module}/scripts/"
    destination = "/tmp/keycloak-scripts"
  }

  provisioner "remote-exec" {
    inline = [
      "chmod +x /tmp/keycloak-scripts/*.sh",
    ]
  }
}

# Deploy Keycloak
resource "null_resource" "deploy_keycloak" {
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
ADMIN_USER=$(printf '%s' '${base64encode(var.admin_user)}' | base64 -d)
ADMIN_PASSWORD_B64='${base64encode(nonsensitive(local.admin_password))}'
DB_PASSWORD_B64='${base64encode(nonsensitive(local.db_password))}'
ORCHESTRATOR_ADMIN_EMAIL=$(printf '%s' '${base64encode(var.orchestrator_admin_email)}' | base64 -d)
ORCHESTRATOR_ADMIN_PASSWORD_B64='${base64encode(nonsensitive(var.orchestrator_admin_password))}'
DB_HOST=$(printf '%s' '${base64encode(var.db_host)}' | base64 -d)
DB_PORT=$(printf '%s' '${base64encode(var.db_port)}' | base64 -d)
DB_NAME=$(printf '%s' '${base64encode(var.db_name)}' | base64 -d)
DB_USERNAME=$(printf '%s' '${base64encode(var.db_username)}' | base64 -d)
VERSION=$(printf '%s' '${base64encode(var.keycloak_version)}' | base64 -d)
EOF
    destination = "/tmp/keycloak.env"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -E ENV_FILE=/tmp/keycloak.env /tmp/keycloak-scripts/install-keycloak.sh; shred -u /tmp/keycloak.env 2>/dev/null || rm -f /tmp/keycloak.env",
    ]
  }
}

# Start Keycloak services
resource "null_resource" "start_keycloak" {
  depends_on = [null_resource.deploy_keycloak]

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
      "export XDG_RUNTIME_DIR=/run/user/$(id -u deploy)",
      "if grep -qE '^POSTGRES_HOST=[^[:space:]]+$' /opt/keycloak/.env; then",
      "  echo 'Using external PostgreSQL; skipping local postgres startup'",
      "else",
      "  cd /opt/keycloak && /usr/bin/podman-compose --env-file .env up -d postgres",
      "  echo 'Waiting for Postgres to become healthy...'",
      "  for i in $(seq 1 120); do",
      "    status=$(/usr/bin/podman inspect -f '{{.State.Health.Status}}' keycloak-postgres 2>/dev/null || echo starting)",
      "    if [[ \"$status\" == 'healthy' ]]; then echo 'Postgres is healthy'; break; fi",
      "    sleep 2",
      "    if [[ $i -eq 60 ]]; then echo 'ERROR: Postgres did not become healthy' >&2; /usr/bin/podman logs keycloak-postgres --tail 50 >&2; exit 1; fi",
      "  done",
      "fi",
      "cd /opt/keycloak && /usr/bin/podman-compose --env-file .env up -d keycloak",
      "echo 'Waiting for Keycloak to become healthy...'",
      "for i in $(seq 1 120); do",
      "  if curl -fsS --max-time 5 http://localhost:9000/health/ready >/dev/null 2>&1; then echo 'Keycloak is healthy'; break; fi",
      "  sleep 2",
      "  if [[ $i -eq 60 ]]; then echo 'ERROR: Keycloak did not become healthy' >&2; /usr/bin/podman logs keycloak --tail 50 >&2; exit 1; fi",
      "done",
      "# The env-var bootstrap admin is unreliable across podman-compose recreations",
      "# (observed on both 25 and 26: every kcadm login fails with invalid_user_",
      "# credentials). Set the admin password deterministically with the documented",
      "# bootstrap-admin command against the stopped instance's data, then restart.",
      "KC_ADMIN_PW=$(grep '^KC_BOOTSTRAP_ADMIN_PASSWORD=' /opt/keycloak/.env | cut -d= -f2-)",
      "KC_ADMIN_USER=$(grep '^KC_BOOTSTRAP_ADMIN_USERNAME=' /opt/keycloak/.env | cut -d= -f2-)",
      "KC_IMAGE=$(/usr/bin/podman inspect keycloak --format '{{.Config.Image}}' 2>/dev/null)",
      "/usr/bin/podman stop keycloak >/dev/null 2>&1 || true",
      "# Via podman-compose run (NOT podman run): the KC_DB_* mapping lives in",
      "# the compose file, so a bare podman run falls back to the embedded H2",
      "# and writes the admin into a throwaway database (observed live).",
      "cd /opt/keycloak && KC_BOOTSTRAP_ADMIN_PASSWORD=\"$KC_ADMIN_PW\" /usr/bin/podman-compose --env-file .env run --rm --no-deps -e KC_BOOTSTRAP_ADMIN_PASSWORD=\"$KC_ADMIN_PW\" keycloak bootstrap-admin user --username \"$KC_ADMIN_USER\" --password:env KC_BOOTSTRAP_ADMIN_PASSWORD",
      "cd /opt/keycloak && /usr/bin/podman-compose --env-file .env up -d keycloak",
      "for i in $(seq 1 120); do",
      "  if curl -fsS --max-time 5 http://localhost:9000/health/ready >/dev/null 2>&1; then echo 'Keycloak is healthy (admin enforced)'; break; fi",
      "  sleep 2",
      "  if [[ $i -eq 60 ]]; then echo 'ERROR: Keycloak did not become healthy after admin enforcement' >&2; exit 1; fi",
      "done",
      "/usr/bin/podman ps",
      "echo 'Keycloak started successfully'",
    ]
  }
}

# Configure realm and client (optional)
resource "null_resource" "configure_keycloak" {
  count      = var.realm_name != "" ? 1 : 0
  depends_on = [null_resource.start_keycloak]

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
REALM=$(printf '%s' '${base64encode(var.realm_name)}' | base64 -d)
CLIENT_ID=$(printf '%s' '${base64encode(var.client_id)}' | base64 -d)
REDIRECT_URIS=$(printf '%s' '${base64encode(join(",", var.client_redirect_uris))}' | base64 -d)
ADMIN_USER=$(printf '%s' '${base64encode(var.admin_user)}' | base64 -d)
ADMIN_PASSWORD_B64='${base64encode(nonsensitive(local.admin_password))}'
# Consumed by configure-keycloak.sh to create the PERMANENT realm admin —
# Keycloak 26 removes the bootstrap admin, and this env file is the only
# source the configure script sees (the /tmp/keycloak.env above is the
# install script's own and is shredded before configure runs).
ORCHESTRATOR_ADMIN_EMAIL=$(printf '%s' '${base64encode(var.orchestrator_admin_email)}' | base64 -d)
ORCHESTRATOR_ADMIN_PASSWORD_B64='${base64encode(nonsensitive(var.orchestrator_admin_password))}'
KEYCLOAK_ADMIN_CLIENT_SECRET_B64='${base64encode(nonsensitive(var.keycloak_admin_client_secret))}'
ORCHESTRATOR_URL=$(printf '%s' '${base64encode(var.orchestrator_url)}' | base64 -d)
EOF
    destination = "/tmp/keycloak-configure.env"
  }

  provisioner "remote-exec" {
    inline = [
      "export XDG_RUNTIME_DIR=/run/user/$(id -u deploy)",
      "ENV_FILE=/tmp/keycloak-configure.env /tmp/keycloak-scripts/configure-keycloak.sh; shred -u /tmp/keycloak-configure.env 2>/dev/null || rm -f /tmp/keycloak-configure.env",
    ]
  }
}
