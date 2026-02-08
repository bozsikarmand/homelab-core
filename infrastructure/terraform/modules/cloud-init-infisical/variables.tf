variable "hostname" {
  description = "VM hostname"
  type        = string
  default     = "infisical"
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

variable "os_type" {
  description = "Operating system type (oracle, almalinux, rocky)"
  type        = string
  default     = "oracle"
}
