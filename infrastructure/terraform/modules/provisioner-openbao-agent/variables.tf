variable "vm_ip" {
  description = "IP address of the target VM (CIDR notation stripped)"
  type        = string
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key for provisioning"
  type        = string
  sensitive   = true
}

variable "ssh_user" {
  description = "SSH user on the target VM"
  type        = string
  default     = "deploy"
}

variable "ssh_jump_host" {
  description = "SSH bastion/jump host (user@host format)"
  type        = string
  default     = ""
}

variable "ssh_bastion_key_path" {
  description = "Path to SSH private key for the bastion host"
  type        = string
  default     = ""
  sensitive   = true
}

variable "openbao_addr" {
  description = "OpenBao API address (https://host:8200)"
  type        = string
}

variable "role_id" {
  description = "AppRole role_id for this VM"
  type        = string
  sensitive   = true
}

variable "secret_id" {
  description = "AppRole secret_id for this VM"
  type        = string
  sensitive   = true
}

variable "openbao_version" {
  description = "OpenBao version to install"
  type        = string
  default     = "2.1.0"
  validation {
    condition     = var.openbao_version == null || var.openbao_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.openbao_version))
    error_message = "openbao_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "service_id" {
  description = "Service instance ID (for template paths)"
  type        = string
}

variable "vm_role" {
  description = "VM role (db, web, proxy, app) — determines which templates to render"
  type        = string
}

variable "template_configs" {
  description = "List of template configurations: source (OpenBao template), destination (file path on VM)"
  type = list(object({
    source      = string
    destination = string
    command     = optional(string, "")
  }))
  default = []
}

variable "skip_tls_verify" {
  description = "Skip TLS verification for OpenBao (self-signed certs)"
  type        = bool
  default     = true
}

variable "depends_on_resources" {
  description = "Explicit dependency list (ensures Agent is installed after DB/app setup)"
  type        = list(string)
  default     = []
}
