variable "ssh_host" {
  description = "SSH host to connect to"
  type        = string
}

variable "ssh_user" {
  description = "SSH username"
  type        = string
  default     = "deploy"
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key"
  type        = string
}

variable "ssh_port" {
  description = "SSH port"
  type        = number
  default     = 22
}

# Traefik configuration
variable "traefik_version" {
  description = "Traefik version"
  type        = string
  default     = "3.6.11"
  validation {
    condition     = var.traefik_version == null || var.traefik_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.traefik_version))
    error_message = "traefik_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "traefik_config_dir" {
  description = "Traefik configuration directory"
  type        = string
  default     = "/etc/traefik"

  validation {
    condition     = can(regex("^[-_.~/a-zA-Z0-9]+$", var.traefik_config_dir))
    error_message = "traefik_config_dir must be a valid absolute path (alphanumeric, ., _, -, ~, /)."
  }
}

# Dynamic routing configurations
variable "routing_configs" {
  description = "Map of filename (without .yml) to YAML content for Traefik dynamic configs"
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for name in keys(var.routing_configs) : can(regex("^[a-zA-Z0-9_-]+$", name))
    ])
    error_message = "Routing config filenames must contain only alphanumeric characters, underscores, and hyphens."
  }
}

# Domain and SSL
variable "domain" {
  description = "Primary domain name for the server"
  type        = string
  default     = ""
}

# Cloudflare Tunnel (mandatory for this architecture)
variable "cloudflare_tunnel_enabled" {
  description = "Enable Cloudflare Tunnel (mandatory - no external ports)"
  type        = bool
  default     = true
}

variable "cloudflare_tunnel_token" {
  description = "Cloudflare Tunnel token (legacy: prefer rendered token file)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cloudflare_tunnel_token_file" {
  description = "Path to a rendered OpenBao Agent token file"
  type        = string
  default     = "/var/lib/openbao-agent/rendered/cloudflare-token"
}

# Cloudflare Origin Certificate for Full (strict) SSL
variable "cloudflare_origin_cert" {
  description = "Cloudflare Origin Certificate (PEM format) for Full strict SSL"
  type        = string
  sensitive   = true
  default     = ""
}

variable "cloudflare_origin_key" {
  description = "Cloudflare Origin Certificate private key (PEM format)"
  type        = string
  sensitive   = true
  default     = ""
}

# SSH Bastion/Jump host configuration
variable "bastion_host" {
  description = "SSH bastion/jump host for accessing VMs on private networks"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "SSH user for bastion host"
  type        = string
  default     = "terraform"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

# HTTP provider (orchestrator API)
variable "http_provider_url" {
  description = "URL for Traefik HTTP provider (orchestrator API endpoint)"
  type        = string
  default     = ""
}

# WARP access configuration
variable "warp_access_enabled" {
  description = "Enable direct HTTPS access via Cloudflare WARP (binds to all interfaces instead of localhost only)"
  type        = bool
  default     = false
}

# WireGuard-over-WebSocket VPN (wstunnel)
variable "wstunnel_enabled" {
  description = "Install wstunnel + WireGuard Easy VPN on the proxy VM"
  type        = bool
  default     = true
}

variable "wstunnel_domain" {
  description = "Public hostname for the VPN endpoint (e.g., vpn.example.com)"
  type        = string
  default     = ""
}

variable "wstunnel_prefix" {
  description = "Secret WebSocket upgrade path prefix for wstunnel clients"
  type        = string
  sensitive   = true
  default     = ""
}

variable "wg_easy_ui_password" {
  description = "Initial admin password for the wg-easy web UI"
  type        = string
  sensitive   = true
  default     = ""
}
