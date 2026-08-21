variable "ssh_host" {
  description = "SSH host IP address"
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

variable "bastion_host" {
  description = "SSH bastion/jump host"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "SSH user for bastion host"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

variable "domain" {
  description = "Base domain for the homelab"
  type        = string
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
}

variable "wg_easy_ui_password" {
  description = "Initial admin password for the wg-easy web UI"
  type        = string
  sensitive   = true
}
