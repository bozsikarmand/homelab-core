variable "hostname" {
  description = "Hostname for the VM"
  type        = string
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
}

variable "ssh_authorized_keys" {
  description = "SSH public keys"
  type        = list(string)
}

variable "password_hash" {
  description = "Hashed password for the user (optional)"
  type        = string
  default     = null
  sensitive   = true
}

variable "os_type" {
  description = "Operating system type: almalinux, rocky, oracle"
  type        = string
  default     = "almalinux"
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
