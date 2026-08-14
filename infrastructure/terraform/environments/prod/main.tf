# =============================================================================
# Homelab Core Infrastructure - OpenBao + Proxy
# =============================================================================
# OpenBao secrets manager + Shared reverse proxy (Traefik + Cloudflare Tunnel)
# Secrets are stored in OpenBao after initial deployment
# =============================================================================

terraform {
  required_version = ">= 1.5.0"

  # Remote state backend: GitLab-managed Terraform state.
  # Configuration is supplied at runtime via TF_HTTP_* environment variables
  # so that credentials never live in this repository.
  backend "http" {}

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.111.1"
    }
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "5.10.1"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.0"
    }
  }
}

# =============================================================================
# Variables for secrets (from environment or tfvars)
# =============================================================================

variable "proxmox_api_token" {
  description = "Proxmox API token (format: user@realm!tokenid=secret)"
  type        = string
  sensitive   = true
}

# =============================================================================
# Providers
# =============================================================================

provider "proxmox" {
  endpoint = var.proxmox_endpoint
  insecure = var.proxmox_insecure

  api_token = var.proxmox_api_token

  ssh {
    agent       = true
    username    = var.proxmox_ssh_user
    private_key = file(var.ssh_private_key_path)
  }
}

locals {
  ssh_public_keys = [file(var.ssh_public_key_path)]
}

# =============================================================================
# OPENBAO VM - Secrets Manager
# =============================================================================

module "cloud_init_openbao" {
  source = "../../modules/cloud-init-openbao"

  hostname            = "homelab-openbao"
  username            = var.deploy_user
  ssh_authorized_keys = local.ssh_public_keys
  os_type             = var.os_type
}

module "openbao_vm" {
  source = "../../modules/proxmox-vm"

  vm_name     = "homelab-openbao"
  vm_id       = var.openbao_vm_id
  target_node = var.proxmox_node
  description = "OpenBao - Self-hosted secrets manager"
  tags        = ["homelab", "openbao", "secrets", "security"]

  # Hardware
  cpu_cores = var.openbao_cpu_cores
  memory_mb = var.openbao_memory_mb
  disk_size = var.openbao_disk_size
  hugepages = ""

  # Network
  network_bridge = var.network_bridge
  ip_address     = var.openbao_ip_address
  gateway        = var.gateway
  dns_servers    = var.dns_servers

  # OS
  os_type    = var.os_type
  os_version = var.os_version

  # Cloud-init
  cloud_init_user       = var.deploy_user
  cloud_init_ssh_keys   = local.ssh_public_keys
  cloud_init_user_data  = module.cloud_init_openbao.user_data
  cloud_init_datastore  = var.cloud_init_datastore
  cloud_image_datastore = var.cloud_image_datastore

  # Storage
  storage_pool = var.storage_pool

  # SSH
  ssh_jump_host        = var.ssh_jump_host
  ssh_private_key_path = var.ssh_private_key_path
  ssh_bastion_key_path = var.ssh_bastion_key_path
  ssh_bastion_user     = var.proxmox_ssh_user

  # Startup
  startup_order = 1
  startup_delay = 0
}

module "provisioner_openbao" {
  source     = "../../modules/provisioner-openbao"
  depends_on = [module.openbao_vm]

  ssh_host             = module.openbao_vm.ip_address
  ssh_user             = var.deploy_user
  ssh_private_key_path = var.ssh_private_key_path

  # Bastion
  bastion_host             = var.ssh_jump_host
  bastion_user             = var.proxmox_ssh_user
  bastion_private_key_path = var.ssh_bastion_key_path

  # OpenBao
  api_addr        = "http://${module.openbao_vm.ip_address}:8200"
  openbao_version = var.openbao_version
  storage_backend = var.openbao_storage_backend
  enable_ui       = var.openbao_enable_ui

  kv_mount_path    = var.openbao_kv_mount_path
  approle_name     = var.openbao_approle_name
  approle_policies = var.openbao_approle_policies

  # Hardening
  admin_password = var.openbao_admin_password
  allowed_ips    = var.openbao_allowed_ips
  enable_tls     = var.openbao_enable_tls
}

# =============================================================================
# VAULT PROVIDER - OpenBao (secret generation + storage)
# =============================================================================
# Generates passwords and writes all secrets to OpenBao.
# Requires SSH tunnel: ssh -L 8200:192.168.100.20:8200 root@<proxmox-ip> -N
# First run (no AppRole creds): deploy.sh sets VAULT_TOKEN=not-configured
# so the provider skips auth_login. All vault resources have count=0.
# =============================================================================

provider "vault" {
  address          = var.openbao_address
  skip_tls_verify  = true
  skip_child_token = true

  auth_login {
    path = "auth/approle/login"
    parameters = {
      role_id   = var.openbao_approle_role_id
      secret_id = var.openbao_approle_secret_id
    }
  }
}

# =============================================================================
# SECRET GENERATION - Auto-generate passwords for downstream services
# =============================================================================
# Generated on first apply, stored in state + OpenBao. Subsequent applies
# reuse the same passwords. View in OpenBao UI: secret/oracle-apex-prod
# =============================================================================

resource "random_password" "oracle_sys" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "apex_admin" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "apex_public_user" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "apex_listener" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "apex_rest_public_user" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "ords_public_user" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "oracle_workspace" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "oracle_dev" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "oracle_lib" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "oracle_lib_log" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "portfolio_schema" {
  count   = var.openbao_approle_role_id != "" ? 1 : 0
  length  = 24
  special = false
}

# Write oracle-apex-prod secrets to OpenBao
resource "vault_kv_secret_v2" "oracle_apex_prod" {
  count = var.openbao_approle_role_id != "" ? 1 : 0
  mount = var.openbao_kv_mount_path
  name  = "oracle-apex-prod"

  data_json = jsonencode({
    # infra - Infrastructure
    "infra-proxmox-api-token" = var.proxmox_api_token
    # db - Database
    "db-sys-password" = random_password.oracle_sys[0].result
    # apex - APEX platform
    "apex-admin-password"            = random_password.apex_admin[0].result
    "apex-admin-email"               = var.apex_admin_email
    "apex-public-user-password"      = random_password.apex_public_user[0].result
    "apex-listener-password"         = random_password.apex_listener[0].result
    "apex-rest-public-user-password" = random_password.apex_rest_public_user[0].result
    # ords - ORDS middleware
    "ords-public-user-password" = random_password.ords_public_user[0].result
    # ws - Workspace / application
    "ws-name"               = var.apex_workspace_name
    "ws-schema"             = upper(var.apex_workspace_name)
    "ws-password"           = random_password.oracle_workspace[0].result
    "ws-dev-username"       = var.oracle_dev_username
    "ws-dev-password"       = random_password.oracle_dev[0].result
    "ws-dev-email"          = var.apex_dev_email
    "ws-lib-password"       = random_password.oracle_lib[0].result
    "ws-lib-log-password"   = random_password.oracle_lib_log[0].result
    "ws-portfolio-password" = random_password.portfolio_schema[0].result
  })
}

# Write Cloudflare secrets to OpenBao
resource "vault_kv_secret_v2" "cloudflare" {
  count = var.openbao_approle_role_id != "" && var.cloudflare_tunnel_token != "" ? 1 : 0
  mount = var.openbao_kv_mount_path
  name  = "cloudflare"

  data_json = jsonencode({
    "tunnel-token" = var.cloudflare_tunnel_token
    "origin-cert"  = var.cloudflare_origin_cert
    "origin-key"   = var.cloudflare_origin_key
  })
}

# =============================================================================
# PROXY VM - Shared Reverse Proxy (Traefik + Cloudflare Tunnel)
# =============================================================================

module "cloud_init_proxy" {
  count  = var.proxy_vm_id != null ? 1 : 0
  source = "../../modules/cloud-init-proxy"

  hostname            = "homelab-proxy"
  username            = var.deploy_user
  ssh_authorized_keys = local.ssh_public_keys
  os_type             = var.os_type
}

module "proxy_vm" {
  count  = var.proxy_vm_id != null ? 1 : 0
  source = "../../modules/proxmox-vm"

  vm_name     = "homelab-proxy"
  vm_id       = var.proxy_vm_id
  target_node = var.proxmox_node
  description = "Shared reverse proxy - Traefik + Cloudflare Tunnel"
  tags        = ["homelab", "proxy", "traefik", "cloudflare"]

  # Hardware
  cpu_cores = var.proxy_cpu_cores
  memory_mb = var.proxy_memory_mb
  disk_size = var.proxy_disk_size
  hugepages = ""

  # Network
  network_bridge = var.network_bridge
  ip_address     = var.proxy_ip_address
  gateway        = var.gateway
  dns_servers    = var.dns_servers

  # OS
  os_type    = var.os_type
  os_version = var.os_version

  # Cloud-init
  cloud_init_user       = var.deploy_user
  cloud_init_ssh_keys   = local.ssh_public_keys
  cloud_init_user_data  = module.cloud_init_proxy[0].user_data
  cloud_init_datastore  = var.cloud_init_datastore
  cloud_image_datastore = var.cloud_image_datastore

  # Storage
  storage_pool = var.storage_pool

  # SSH
  ssh_jump_host        = var.ssh_jump_host
  ssh_private_key_path = var.ssh_private_key_path
  ssh_bastion_key_path = var.ssh_bastion_key_path
  ssh_bastion_user     = var.proxmox_ssh_user

  # Startup - after OpenBao
  startup_order = 3
  startup_delay = 10
}

module "provisioner_proxy" {
  count      = var.proxy_vm_id != null ? 1 : 0
  source     = "../../modules/provisioner-proxy"
  depends_on = [module.proxy_vm]

  ssh_host             = module.proxy_vm[0].ip_address
  ssh_user             = var.deploy_user
  ssh_private_key_path = var.ssh_private_key_path

  # Bastion
  bastion_host             = var.ssh_jump_host
  bastion_user             = var.proxmox_ssh_user
  bastion_private_key_path = var.ssh_bastion_key_path

  # Traefik
  traefik_version = var.traefik_version
  domain          = var.proxy_domain

  # Dynamic routing for services exposed via Traefik.
  # wstunnel provides a WireGuard tunnel over standard WebSocket (GET upgrade),
  # which works through Cloudflare Tunnel and Traefik.
  routing_configs = {
    wstunnel = yamlencode({
      http = {
        routers = {
          wstunnel = {
            rule        = "Host(`vpn.${var.proxy_domain}`)"
            service     = "wstunnel"
            entryPoints = ["websecure"]
          }
        }
        services = {
          wstunnel = {
            loadBalancer = {
              servers = [
                { url = "http://127.0.0.1:8081" }
              ]
            }
          }
        }
      }
    })
  }

  # Cloudflare
  cloudflare_tunnel_enabled = var.cloudflare_tunnel_token != ""
  cloudflare_tunnel_token   = var.cloudflare_tunnel_token
  cloudflare_origin_cert    = var.cloudflare_origin_cert
  cloudflare_origin_key     = var.cloudflare_origin_key
}

# =============================================================================
# HEADSCALE VM - Self-hosted Tailscale control plane
# =============================================================================
# Outputs
# =============================================================================

output "openbao_vm_ip" {
  description = "OpenBao VM IP address"
  value       = module.openbao_vm.ip_address
}

output "openbao_api_addr" {
  description = "OpenBao API address"
  value       = "${var.openbao_enable_tls ? "https" : "http"}://${module.openbao_vm.ip_address}:8200"
}

output "openbao_credentials_info" {
  description = "How to get OpenBao credentials"
  value       = <<-EOT
    SSH into the VM and read the credentials:
      ssh -J ${var.proxmox_ssh_user}@${var.ssh_jump_host} ${var.deploy_user}@${module.openbao_vm.ip_address}
      cat ~/.openbao/approle-credentials.json
      cat ~/.openbao/init-output.json
  EOT
}

output "secrets_status" {
  description = "Generated secrets status"
  sensitive   = true
  value       = var.openbao_approle_role_id != "" ? "Secrets generated and stored in OpenBao (secret/oracle-apex-prod, secret/cloudflare). View in OpenBao UI." : "Secrets not yet generated. Re-run with AppRole credentials."
}

output "proxy_vm_ip" {
  description = "Proxy VM IP address"
  value       = var.proxy_vm_id != null ? module.proxy_vm[0].ip_address : "Not deployed"
}


output "summary" {
  description = "Homelab Core infrastructure summary"
  value       = <<-EOT
    ============================================================
    HOMELAB CORE INFRASTRUCTURE
    ============================================================

    OPENBAO VM (Secrets Manager)
      IP:       ${module.openbao_vm.ip_address}
      SSH:      ssh -J ${var.proxmox_ssh_user}@${var.ssh_jump_host} ${var.deploy_user}@${module.openbao_vm.ip_address}
      API:      ${var.openbao_enable_tls ? "https" : "http"}://${module.openbao_vm.ip_address}:8200
      UI:       ${var.openbao_enable_tls ? "https" : "http"}://${module.openbao_vm.ip_address}:8200/ui
      TLS:      ${var.openbao_enable_tls ? "Enabled (self-signed)" : "Disabled"}
      Firewall: ${var.openbao_allowed_ips != "" ? "Enabled (${var.openbao_allowed_ips})" : "Open"}

    ${var.proxy_vm_id != null ? "PROXY VM (Reverse Proxy + VPN)\n      IP:       ${module.proxy_vm[0].ip_address}\n      SSH:      ssh -J ${var.proxmox_ssh_user}@${var.ssh_jump_host} ${var.deploy_user}@${module.proxy_vm[0].ip_address}\n      Traefik:  ${var.traefik_version}\n      Domain:   ${var.proxy_domain}\n      WireGuard: 10.200.200.1\n      wstunnel: vpn.${var.proxy_domain}" : "PROXY VM: Not configured"}

    NEXT STEPS:
      1. SSH into OpenBao VM
      2. Get AppRole credentials: cat ~/.openbao/approle-credentials.json
      3. Configure WireGuard clients to use wstunnel at vpn.${var.proxy_domain}

    ============================================================
  EOT
}
