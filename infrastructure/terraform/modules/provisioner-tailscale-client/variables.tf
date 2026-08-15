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
  description = "Bastion host for SSH jump"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "Bastion SSH user"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host"
  type        = string
  default     = null
}

variable "headscale_url" {
  description = "Headscale server URL (e.g., https://headscale.example.com)"
  type        = string
}

variable "auth_key" {
  description = "Headscale pre-auth key for this node"
  type        = string
  sensitive   = true
}

variable "tags" {
  description = "Tailscale tags to apply to this node"
  type        = list(string)
  default     = ["tag:homelab"]
}

variable "accept_routes" {
  description = "Accept routes advertised by other Tailscale nodes"
  type        = bool
  default     = true
}

variable "advertise_routes" {
  description = "Routes to advertise to the Tailscale network"
  type        = list(string)
  default     = []
}

variable "operator" {
  description = "Unix user allowed to manage tailscale without sudo"
  type        = string
  default     = "root"
}

variable "tailscale_version" {
  description = "Tailscale version to install (latest if empty)"
  type        = string
  default     = ""
  validation {
    condition     = var.tailscale_version == null || var.tailscale_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.tailscale_version))
    error_message = "tailscale_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}
