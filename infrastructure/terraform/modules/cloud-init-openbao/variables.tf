variable "hostname" {
  description = "VM hostname"
  type        = string
  default     = "openbao"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.hostname)) && length(var.hostname) <= 63
    error_message = "hostname must be a valid RFC 1123 label (lowercase alphanumeric plus hyphens, max 63 chars)."
  }
}

variable "username" {
  description = "Deploy user name"
  type        = string
  default     = "deploy"

  validation {
    condition     = can(regex("^[a-z_]([a-z0-9_-]{0,31})$", var.username))
    error_message = "username must be a valid Linux username (max 32 chars: a-z, 0-9, _, -)."
  }
}

variable "ssh_authorized_keys" {
  description = "SSH public keys for the deploy user"
  type        = list(string)

  validation {
    condition = alltrue([
      for key in var.ssh_authorized_keys : can(regex("^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519|sk-ecdsa-sha2-nistp(256|384|521))\\s+[A-Za-z0-9+/]+=*", key))
    ])
    error_message = "Each SSH authorized key must be a valid public key starting with a recognized algorithm."
  }
}

variable "password_hash" {
  description = "Hashed password for console login (optional)"
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.password_hash == null || can(regex("^\\$[0-9a-zA-Z./$]+$", var.password_hash))
    error_message = "password_hash must be a non-empty password hash starting with '$' (e.g. $y$, $6$)."
  }
}

variable "os_type" {
  description = "Operating system type (oracle, almalinux, rocky)"
  type        = string
  default     = "oracle"
}
