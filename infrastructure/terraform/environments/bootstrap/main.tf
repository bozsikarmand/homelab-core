# =============================================================================
# Bootstrap Environment - Infisical Only
# This deploys only the Infisical VM without requiring secrets
# After setup, use the prod environment for full deployment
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
  }
}

locals {
  ssh_public_keys = [file(var.ssh_public_key_path)]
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

# =============================================================================
# INFISICAL VM - Self-hosted secrets manager
# =============================================================================

module "cloud_init_infisical" {
  source = "../../modules/cloud-init-infisical"

  hostname            = "homelab-infisical"
  username            = var.deploy_user
  ssh_authorized_keys = local.ssh_public_keys
  os_type             = var.os_type
}

module "infisical_vm" {
  source = "../../modules/proxmox-vm"

  vm_name     = "homelab-infisical"
  vm_id       = var.infisical_vm_id
  target_node = var.proxmox_node
  description = "Infisical - Self-hosted secrets manager"
  tags        = ["homelab", "infisical", "secrets", "security"]

  # Hardware
  cpu_cores = var.infisical_cpu_cores
  memory_mb = var.infisical_memory_mb
  disk_size = var.infisical_disk_size
  hugepages = ""

  # Network
  network_bridge = var.network_bridge
  ip_address     = var.infisical_ip_address
  gateway        = var.gateway
  dns_servers    = var.dns_servers

  # OS
  os_type    = var.os_type
  os_version = var.os_version

  # Cloud-init
  cloud_init_user       = var.deploy_user
  cloud_init_ssh_keys   = local.ssh_public_keys
  cloud_init_user_data  = module.cloud_init_infisical.user_data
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
  startup_order = 2
  startup_delay = 10
}

module "provisioner_infisical" {
  source     = "../../modules/provisioner-infisical"
  depends_on = [module.infisical_vm]

  ssh_host             = module.infisical_vm.ip_address
  ssh_user             = var.deploy_user
  ssh_private_key_path = var.ssh_private_key_path

  # Bastion
  bastion_host             = var.ssh_jump_host
  bastion_user             = var.proxmox_ssh_user
  bastion_private_key_path = var.ssh_bastion_key_path

  # Infisical
  domain   = var.infisical_domain
  site_url = var.infisical_site_url
}

output "infisical_ip" {
  description = "Infisical VM IP address"
  value       = module.infisical_vm.ip_address
}

output "next_steps" {
  description = "Next steps after bootstrap"
  value       = <<-EOT

    ============================================================
    BOOTSTRAP COMPLETE - Next Steps:
    ============================================================

    1. Start SSH tunnel:
       ssh -L 18080:192.168.100.12:8080 root@192.168.1.156 -fN

    2. Open Infisical in browser:
       http://localhost:18080

    3. Create account and setup:
       - Create "homelab-core" project with "prod" environment
       - Add secrets: proxmox-api-token, cloudflare-tunnel-token,
                      cloudflare-origin-cert, cloudflare-origin-key
       - Create Machine Identity "terraform-homelab-core"
       - Copy Project ID, Client ID, Client Secret

    4. Set environment variables:
       export TF_VAR_infisical_client_id="..."
       export TF_VAR_infisical_client_secret="..."

    5. Update terraform.tfvars in prod environment:
       infisical_project_id = "<your-project-id>"

    6. Deploy full homelab-core:
       cd ../prod
       tofu apply

    ============================================================
  EOT
}
