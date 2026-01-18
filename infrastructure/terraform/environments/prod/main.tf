terraform {
  required_version = ">= 1.5.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.70.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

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
# PROXY VM - Traefik + Cloudflare Tunnel
# =============================================================================

module "cloud_init_proxy" {
  source = "../../modules/cloud-init-proxy"

  hostname            = "homelab-proxy"
  username            = var.deploy_user
  ssh_authorized_keys = local.ssh_public_keys
  os_type             = var.os_type

  backend_hosts = var.proxy_backend_hosts
}

module "proxy_vm" {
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
  cloud_init_user      = var.deploy_user
  cloud_init_ssh_keys  = local.ssh_public_keys
  cloud_init_user_data = module.cloud_init_proxy.user_data
  cloud_init_datastore = var.cloud_init_datastore
  cloud_image_datastore = var.cloud_image_datastore

  # Storage
  storage_pool = var.storage_pool

  # SSH
  ssh_jump_host        = var.ssh_jump_host
  ssh_private_key_path = var.ssh_private_key_path

  # Startup
  startup_order = 1
  startup_delay = 0
}

module "provisioner_proxy" {
  source     = "../../modules/provisioner-proxy"
  depends_on = [module.proxy_vm]

  ssh_host             = module.proxy_vm.ip_address
  ssh_user             = var.deploy_user
  ssh_private_key_path = var.ssh_private_key_path

  # Bastion
  bastion_host = var.ssh_jump_host
  bastion_user = var.proxmox_ssh_user

  # Traefik
  traefik_version = var.traefik_version
  domain          = var.proxy_domain

  # Dynamic routing configs (can be extended by other projects)
  routing_configs = var.proxy_routing_configs

  # Cloudflare
  cloudflare_tunnel_enabled = true
  cloudflare_tunnel_token   = var.cloudflare_tunnel_token
  cloudflare_origin_cert    = var.cloudflare_origin_cert
  cloudflare_origin_key     = var.cloudflare_origin_key
  warp_access_enabled       = var.warp_access_enabled
}

# =============================================================================
# HEADSCALE VM - Self-hosted Tailscale coordination server
# =============================================================================

module "cloud_init_headscale" {
  source = "../../modules/cloud-init-headscale"

  hostname            = "homelab-headscale"
  username            = var.deploy_user
  ssh_authorized_keys = local.ssh_public_keys
  os_type             = var.os_type
}

module "headscale_vm" {
  source = "../../modules/proxmox-vm"

  vm_name     = "homelab-headscale"
  vm_id       = var.headscale_vm_id
  target_node = var.proxmox_node
  description = "Headscale - Self-hosted Tailscale coordination server"
  tags        = ["homelab", "headscale", "vpn", "wireguard"]

  # Hardware
  cpu_cores = var.headscale_cpu_cores
  memory_mb = var.headscale_memory_mb
  disk_size = var.headscale_disk_size
  hugepages = ""

  # Network
  network_bridge = var.network_bridge
  ip_address     = var.headscale_ip_address
  gateway        = var.gateway
  dns_servers    = var.dns_servers

  # OS
  os_type    = var.os_type
  os_version = var.os_version

  # Cloud-init
  cloud_init_user      = var.deploy_user
  cloud_init_ssh_keys  = local.ssh_public_keys
  cloud_init_user_data = module.cloud_init_headscale.user_data
  cloud_init_datastore = var.cloud_init_datastore
  cloud_image_datastore = var.cloud_image_datastore

  # Storage
  storage_pool = var.storage_pool

  # SSH
  ssh_jump_host        = var.ssh_jump_host
  ssh_private_key_path = var.ssh_private_key_path

  # Startup
  startup_order = 2
  startup_delay = 10
}

module "provisioner_headscale" {
  source     = "../../modules/provisioner-headscale"
  depends_on = [module.headscale_vm]

  ssh_host             = module.headscale_vm.ip_address
  ssh_user             = var.deploy_user
  ssh_private_key_path = var.ssh_private_key_path

  # Bastion
  bastion_host = var.ssh_jump_host
  bastion_user = var.proxmox_ssh_user

  # Headscale
  headscale_version = var.headscale_version
  server_url        = var.headscale_server_url
  base_domain       = var.headscale_base_domain
  derp_enabled      = var.headscale_derp_enabled
  ui_enabled        = var.headscale_ui_enabled
  initial_users     = var.headscale_initial_users
}
