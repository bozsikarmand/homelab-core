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
  description = "Path to SSH private key for bastion host (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

variable "domain" {
  description = "Domain for Infisical (e.g., infisical.armands.dev)"
  type        = string
}

variable "site_url" {
  description = "Full site URL for Infisical (e.g., https://infisical.armands.dev)"
  type        = string
}
