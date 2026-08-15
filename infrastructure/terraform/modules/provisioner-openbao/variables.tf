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

variable "api_addr" {
  description = "OpenBao API address (e.g., http://192.168.100.21:8200)"
  type        = string
}

variable "cluster_addr" {
  description = "OpenBao cluster address (e.g., http://192.168.100.21:8201)"
  type        = string
  default     = ""
}

variable "openbao_version" {
  description = "OpenBao version"
  type        = string
  default     = "2.5.1"
  validation {
    condition     = var.openbao_version == null || var.openbao_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.openbao_version))
    error_message = "openbao_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "storage_backend" {
  description = "Storage backend (file, raft)"
  type        = string
  default     = "file"
}

variable "enable_ui" {
  description = "Enable OpenBao web UI"
  type        = bool
  default     = true
}

variable "kv_mount_path" {
  description = "Path to mount KV v2 secrets engine"
  type        = string
  default     = "secret"
}

variable "approle_name" {
  description = "Name of the AppRole to create"
  type        = string
  default     = "provisioner"
}

variable "approle_policies" {
  description = "Policies to attach to the AppRole"
  type        = list(string)
  default     = ["default"]
}

# Hardening variables
variable "admin_password" {
  description = "Password for admin user (if empty, no admin user created)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "allowed_ips" {
  description = "Comma-separated list of IPs allowed to access OpenBao (if empty, firewall not configured)"
  type        = string
  default     = ""
}

variable "enable_tls" {
  description = "Enable TLS (HTTPS) for OpenBao"
  type        = bool
  default     = true
}

variable "enable_database_engine" {
  description = "Enable Database secret engine for dynamic credential generation"
  type        = bool
  default     = true
}

variable "enable_audit_log" {
  description = "Enable audit logging of all API requests"
  type        = bool
  default     = true
}

variable "shamir_shares" {
  description = "Number of Shamir unseal key shares. Use 1 for single-operator homelab, 3-5 for shared environments."
  type        = number
  default     = 3
}

variable "shamir_threshold" {
  description = "Number of shares required to unseal. Must be <= shamir_shares."
  type        = number
  default     = 2
}
