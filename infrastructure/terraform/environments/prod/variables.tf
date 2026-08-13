# =============================================================================
# Homelab Core Infrastructure - Variables
# =============================================================================

# =============================================================================
# Proxmox Configuration
# =============================================================================

variable "proxmox_endpoint" {
  description = "Proxmox API endpoint URL"
  type        = string
}

variable "proxmox_insecure" {
  description = "Skip TLS verification for Proxmox API"
  type        = bool
  default     = false
}

variable "proxmox_node" {
  description = "Proxmox node name"
  type        = string
}

variable "proxmox_ssh_user" {
  description = "SSH user for Proxmox host"
  type        = string
  default     = "root"
}

# =============================================================================
# SSH Configuration
# =============================================================================

variable "ssh_private_key_path" {
  description = "Path to SSH private key"
  type        = string
  default     = "~/.ssh/id_rsa"
}

variable "ssh_public_key_path" {
  description = "Path to SSH public key"
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

variable "ssh_jump_host" {
  description = "SSH jump host (e.g., root@proxmox-ip)"
  type        = string
  default     = null
}

variable "ssh_bastion_key_path" {
  description = "Path to SSH private key for bastion/jump host"
  type        = string
  default     = null
}

variable "deploy_user" {
  description = "Deploy user name for VMs"
  type        = string
  default     = "deploy"
}

# =============================================================================
# Network Configuration
# =============================================================================

variable "network_bridge" {
  description = "Network bridge for VMs"
  type        = string
  default     = "vmbr1"
}

variable "gateway" {
  description = "Network gateway"
  type        = string
}

variable "dns_servers" {
  description = "DNS servers"
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

# =============================================================================
# Storage Configuration
# =============================================================================

variable "storage_pool" {
  description = "Proxmox storage pool for VM disks"
  type        = string
  default     = "local-lvm"
}

variable "cloud_init_datastore" {
  description = "Datastore for cloud-init snippets"
  type        = string
  default     = "local"
}

variable "cloud_image_datastore" {
  description = "Datastore for cloud images"
  type        = string
  default     = "local"
}

# =============================================================================
# OS Configuration
# =============================================================================

variable "os_type" {
  description = "Operating system type"
  type        = string
  default     = "oracle"
}

variable "os_version" {
  description = "Operating system version"
  type        = string
  default     = "9"
}

# =============================================================================
# OpenBao VM Configuration
# =============================================================================

variable "openbao_vm_id" {
  description = "VM ID for OpenBao"
  type        = number
  default     = 120
}

variable "openbao_ip_address" {
  description = "IP address for OpenBao VM (CIDR format)"
  type        = string
  default     = "192.168.100.20/24"
}

variable "openbao_cpu_cores" {
  description = "CPU cores for OpenBao VM"
  type        = number
  default     = 2
}

variable "openbao_memory_mb" {
  description = "Memory in MB for OpenBao VM"
  type        = number
  default     = 2048
}

variable "openbao_disk_size" {
  description = "Disk size for OpenBao VM"
  type        = string
  default     = "40G"
}

variable "openbao_version" {
  description = "OpenBao version"
  type        = string
  default     = "2.4.4"
}

variable "openbao_storage_backend" {
  description = "OpenBao storage backend (file, raft)"
  type        = string
  default     = "file"
}

variable "openbao_enable_ui" {
  description = "Enable OpenBao web UI"
  type        = bool
  default     = true
}

variable "openbao_kv_mount_path" {
  description = "Path to mount KV v2 secrets engine"
  type        = string
  default     = "secret"
}

variable "openbao_approle_name" {
  description = "Name of the AppRole to create"
  type        = string
  default     = "provisioner"
}

variable "openbao_approle_policies" {
  description = "Policies to attach to the AppRole"
  type        = list(string)
  default     = ["default"]
}

# =============================================================================
# OpenBao Security/Hardening Configuration
# =============================================================================

variable "openbao_admin_password" {
  description = "Password for OpenBao admin user (if empty, no admin user created)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "openbao_allowed_ips" {
  description = "Comma-separated list of IPs allowed to access OpenBao (e.g., '192.168.100.1,192.168.1.136')"
  type        = string
  default     = ""
}

variable "openbao_enable_tls" {
  description = "Enable TLS (HTTPS) for OpenBao"
  type        = bool
  default     = true
}

# =============================================================================
# OpenBao Vault Provider (for reading secrets after OpenBao is deployed)
# =============================================================================

variable "openbao_address" {
  description = "OpenBao API address for Vault provider (via SSH tunnel: https://localhost:8200)"
  type        = string
  default     = "https://localhost:8200"
}

variable "openbao_approle_role_id" {
  description = "OpenBao AppRole Role ID (from BWS or manual)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "openbao_approle_secret_id" {
  description = "OpenBao AppRole Secret ID (from BWS or manual)"
  type        = string
  default     = ""
  sensitive   = true
}

# =============================================================================
# Proxy VM Configuration
# =============================================================================

variable "proxy_vm_id" {
  description = "VM ID for Proxy (set to null to skip proxy deployment)"
  type        = number
  default     = null
}

variable "proxy_ip_address" {
  description = "IP address for Proxy VM (CIDR format)"
  type        = string
  default     = "192.168.100.10/24"
}

variable "proxy_cpu_cores" {
  description = "CPU cores for Proxy VM"
  type        = number
  default     = 1
}

variable "proxy_memory_mb" {
  description = "Memory in MB for Proxy VM"
  type        = number
  default     = 1024
}

variable "proxy_disk_size" {
  description = "Disk size for Proxy VM"
  type        = string
  default     = "20G"
}

variable "traefik_version" {
  description = "Traefik version to install on proxy"
  type        = string
  default     = "3.2.3"
}

variable "proxy_domain" {
  description = "Primary domain for Traefik TLS"
  type        = string
  default     = ""
}

# =============================================================================
# Cloudflare Configuration (for Proxy VM)
# =============================================================================

variable "cloudflare_tunnel_token" {
  description = "Cloudflare Tunnel token (from BWS or environment)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudflare_origin_cert" {
  description = "Cloudflare Origin certificate PEM (optional)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudflare_origin_key" {
  description = "Cloudflare Origin private key PEM (optional)"
  type        = string
  default     = ""
  sensitive   = true
}

# =============================================================================
# Headscale VPN Configuration
# =============================================================================

variable "headscale_vm_id" {
  description = "VM ID for Headscale VPN control plane"
  type        = number
  default     = 150
}

variable "headscale_ip_address" {
  description = "IP address for Headscale VM (CIDR format)"
  type        = string
  default     = "192.168.100.150/24"
}

variable "headscale_cpu_cores" {
  description = "CPU cores for Headscale VM"
  type        = number
  default     = 1
}

variable "headscale_memory_mb" {
  description = "Memory in MB for Headscale VM"
  type        = number
  default     = 1024
}

variable "headscale_disk_size" {
  description = "Disk size for Headscale VM"
  type        = string
  default     = "20G"
}

variable "headscale_version" {
  description = "Headscale version"
  type        = string
  default     = "0.25.1"
}

variable "headscale_server_url" {
  description = "Public URL for Headscale server (e.g., https://headscale.example.com)"
  type        = string
  default     = ""
}

variable "headscale_base_domain" {
  description = "Base domain for Headscale MagicDNS (e.g., ts.example.com)"
  type        = string
  default     = ""
}

variable "headscale_initial_users" {
  description = "List of initial Headscale users to create"
  type        = list(string)
  default     = []
}

variable "headscale_ui_enabled" {
  description = "Enable Headplane UI for Headscale"
  type        = bool
  default     = true
}

variable "headscale_ui_version" {
  description = "Headplane UI version"
  type        = string
  default     = "0.6.1"
}

variable "headscale_derp_enabled" {
  description = "Enable embedded DERP server for Headscale"
  type        = bool
  default     = true
}

# =============================================================================
# Secret Generation Configuration
# =============================================================================

variable "apex_workspace_name" {
  description = "APEX workspace name (written to OpenBao)"
  type        = string
  default     = "CENTRAL"
}

variable "oracle_dev_username" {
  description = "Oracle developer username (written to OpenBao)"
  type        = string
  default     = "BOZSIKARMAND"
}

variable "apex_admin_email" {
  description = "APEX admin email (written to OpenBao)"
  type        = string
  default     = "admin@armands.dev"
}

variable "apex_dev_email" {
  description = "APEX developer email (written to OpenBao)"
  type        = string
  default     = "admin@armands.dev"
}
