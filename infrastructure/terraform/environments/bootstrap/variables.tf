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

variable "proxmox_api_token" {
  description = "Proxmox API token (format: user@realm!tokenid=secret)"
  type        = string
  sensitive   = true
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
# Infisical VM Configuration
# =============================================================================

variable "infisical_vm_id" {
  description = "VM ID for Infisical"
  type        = number
  default     = 112
}

variable "infisical_ip_address" {
  description = "IP address for Infisical VM (CIDR format)"
  type        = string
  default     = "192.168.100.12/24"
}

variable "infisical_cpu_cores" {
  description = "CPU cores for Infisical VM"
  type        = number
  default     = 2
}

variable "infisical_memory_mb" {
  description = "Memory in MB for Infisical VM"
  type        = number
  default     = 2048
}

variable "infisical_disk_size" {
  description = "Disk size for Infisical VM"
  type        = string
  default     = "40G"
}

# =============================================================================
# Infisical Configuration
# =============================================================================

variable "infisical_domain" {
  description = "Domain for Infisical"
  type        = string
  default     = "infisical.armands.dev"
}

variable "infisical_site_url" {
  description = "Full site URL for Infisical"
  type        = string
  default     = "https://infisical.armands.dev"
}
