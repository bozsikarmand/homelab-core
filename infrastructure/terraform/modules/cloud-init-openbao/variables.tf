variable "hostname" {
  description = "VM hostname"
  type        = string
  default     = "openbao"
}

variable "username" {
  description = "Deploy user name"
  type        = string
  default     = "deploy"
}

variable "ssh_authorized_keys" {
  description = "SSH public keys for the deploy user"
  type        = list(string)
}

variable "password_hash" {
  description = "Hashed password for console login (optional)"
  type        = string
  default     = null
  sensitive   = true
}

variable "os_type" {
  description = "Operating system type (oracle, almalinux, rocky)"
  type        = string
  default     = "oracle"
}
