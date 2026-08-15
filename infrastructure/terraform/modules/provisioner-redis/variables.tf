variable "vm_ip" {
  description = "IP address of the Redis VM"
  type        = string
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key for connecting to VM"
  type        = string
}

variable "bastion_host" {
  description = "SSH bastion/jump host"
  type        = string
  default     = ""
}

variable "bastion_user" {
  description = "SSH bastion user"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host"
  type        = string
  default     = ""
}

variable "redis_version" {
  type    = string
  default = "7-alpine"
  validation {
    condition     = var.redis_version == null || var.redis_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.redis_version))
    error_message = "redis_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "password" {
  type      = string
  sensitive = true
}

variable "depends_on_resource" {
  description = "Resource to depend on (VM creation)"
  type        = any
  default     = null
}
