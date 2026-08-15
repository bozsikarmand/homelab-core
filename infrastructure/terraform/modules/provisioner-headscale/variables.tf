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

# Headscale configuration
variable "headscale_version" {
  description = "Headscale version"
  type        = string
  default     = "0.23.0"
  validation {
    condition     = var.headscale_version == null || var.headscale_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.headscale_version))
    error_message = "headscale_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "server_url" {
  description = "Public URL for Headscale server (e.g., https://headscale.example.com)"
  type        = string
}

variable "base_domain" {
  description = "Base domain for MagicDNS (e.g., ts.example.com)"
  type        = string
}

# DERP server
variable "derp_enabled" {
  description = "Enable embedded DERP server for relaying"
  type        = bool
  default     = true
}

# Web UI
variable "ui_enabled" {
  description = "Enable Headscale UI"
  type        = bool
  default     = true
}

variable "ui_version" {
  description = "Headplane version"
  type        = string
  default     = "0.6.1"
  validation {
    condition     = var.ui_version == null || var.ui_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.ui_version))
    error_message = "ui_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

# Initial users
variable "initial_users" {
  description = "List of initial user names to create"
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for user in var.initial_users : can(regex("^[a-zA-Z0-9_-]+$", user))
    ])
    error_message = "Each Headscale user name must contain only alphanumeric characters, underscores, and hyphens."
  }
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
  description = "Path to SSH private key for bastion host"
  type        = string
  default     = null
}
