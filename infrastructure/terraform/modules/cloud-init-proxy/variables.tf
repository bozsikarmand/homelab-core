variable "hostname" {
  description = "Hostname for the VM"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.hostname)) && length(var.hostname) <= 63
    error_message = "hostname must be a valid RFC 1123 label (lowercase alphanumeric plus hyphens, max 63 chars)."
  }
}

variable "timezone" {
  description = "Timezone"
  type        = string
  default     = "Europe/Budapest"
}

variable "locale" {
  description = "System locale"
  type        = string
  default     = "en_US.UTF-8"
}

variable "username" {
  description = "Primary admin username"
  type        = string
  default     = "deploy"

  validation {
    condition     = can(regex("^[a-z_]([a-z0-9_-]{0,31})$", var.username))
    error_message = "username must be a valid Linux username (max 32 chars: a-z, 0-9, _, -)."
  }
}

variable "ssh_authorized_keys" {
  description = "SSH public keys"
  type        = list(string)

  validation {
    condition = alltrue([
      for key in var.ssh_authorized_keys : can(regex("^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519|sk-ecdsa-sha2-nistp(256|384|521))\\s+[A-Za-z0-9+/]+=*", key))
    ])
    error_message = "Each SSH authorized key must be a valid public key starting with a recognized algorithm."
  }
}

variable "password_hash" {
  description = "Hashed password for the user (optional)"
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.password_hash == null || can(regex("^\\$[0-9a-zA-Z./$]+$", var.password_hash))
    error_message = "password_hash must be a non-empty password hash starting with '$' (e.g. $y$, $6$)."
  }
}

variable "os_type" {
  description = "Operating system type: almalinux, rocky, oracle"
  type        = string
  default     = "oracle"
}

# Network - Backend hosts for routing
variable "backend_hosts" {
  description = "Map of hostname to IP for /etc/hosts entries (e.g., {apex-web = \"192.168.100.20\"})"
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for ip in values(var.backend_hosts) : can(regex("^(([0-9]{1,3})\\.){3}[0-9]{1,3}$", ip))
    ])
    error_message = "Each backend host value must be a valid IPv4 address."
  }
}

variable "ntp_servers" {
  description = "NTP servers"
  type        = list(string)
  default     = ["0.pool.ntp.org", "1.pool.ntp.org", "2.pool.ntp.org"]
}

variable "extra_packages" {
  description = "Additional packages to install"
  type        = list(string)
  default     = []
}
