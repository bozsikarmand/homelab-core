# =============================================================================
# Proxmox Configuration
# =============================================================================

variable "proxmox_endpoint" {
  description = "Proxmox API endpoint URL"
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token (format: user@realm!tokenid=secret)"
  type        = string
  sensitive   = true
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
  default     = "almalinux"
}

variable "os_version" {
  description = "Operating system version"
  type        = string
  default     = "10"
}

# =============================================================================
# Proxy VM Configuration
# =============================================================================

variable "proxy_vm_id" {
  description = "VM ID for proxy"
  type        = number
  default     = 110
}

variable "proxy_ip_address" {
  description = "IP address for proxy VM (CIDR format)"
  type        = string
  default     = "192.168.100.10/24"
}

variable "proxy_cpu_cores" {
  description = "CPU cores for proxy VM"
  type        = number
  default     = 1
}

variable "proxy_memory_mb" {
  description = "Memory in MB for proxy VM"
  type        = number
  default     = 1024
}

variable "proxy_disk_size" {
  description = "Disk size for proxy VM"
  type        = string
  default     = "20G"
}

variable "proxy_domain" {
  description = "Primary domain for Traefik"
  type        = string
  default     = ""
}

variable "proxy_backend_hosts" {
  description = "Map of hostname to IP for /etc/hosts"
  type        = map(string)
  default     = {}
}

variable "proxy_routing_configs" {
  description = "Map of Traefik dynamic routing configs (filename without .yml -> YAML content)"
  type        = map(string)
  default     = {}
}

# =============================================================================
# Traefik Configuration
# =============================================================================

variable "traefik_version" {
  description = "Traefik version"
  type        = string
  default     = "3.2.3"
}

# =============================================================================
# Cloudflare Configuration
# =============================================================================

variable "cloudflare_tunnel_token" {
  description = "Cloudflare Tunnel token"
  type        = string
  sensitive   = true
}

variable "cloudflare_origin_cert" {
  description = "Cloudflare Origin Certificate (PEM)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cloudflare_origin_key" {
  description = "Cloudflare Origin Certificate private key (PEM)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "warp_access_enabled" {
  description = "Enable direct HTTPS access via Cloudflare WARP"
  type        = bool
  default     = false
}

# =============================================================================
# Headscale VM Configuration
# =============================================================================

variable "headscale_vm_id" {
  description = "VM ID for Headscale"
  type        = number
  default     = 111
}

variable "headscale_ip_address" {
  description = "IP address for Headscale VM (CIDR format)"
  type        = string
  default     = "192.168.100.11/24"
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

# =============================================================================
# Headscale Configuration
# =============================================================================

variable "headscale_version" {
  description = "Headscale version"
  type        = string
  default     = "0.23.0"
}

variable "headscale_server_url" {
  description = "Public URL for Headscale server"
  type        = string
}

variable "headscale_base_domain" {
  description = "Base domain for MagicDNS"
  type        = string
}

variable "headscale_derp_enabled" {
  description = "Enable embedded DERP server"
  type        = bool
  default     = true
}

variable "headscale_ui_enabled" {
  description = "Enable Headscale UI"
  type        = bool
  default     = true
}

variable "headscale_initial_users" {
  description = "Initial users to create"
  type        = list(string)
  default     = []
}
