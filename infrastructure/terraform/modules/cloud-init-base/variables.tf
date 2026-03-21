variable "hostname" {
  description = "VM hostname"
  type        = string
}

variable "username" {
  description = "Deploy user name"
  type        = string
  default     = "deploy"
}

variable "ssh_authorized_keys" {
  description = "SSH public keys for the deploy user"
  type        = list(string)
  default     = []
}

variable "password_hash" {
  description = "Optional password hash for the deploy user (enables SSH password auth)"
  type        = string
  default     = null
}

variable "packages" {
  description = "Additional packages to install via cloud-init"
  type        = list(string)
  default     = []
}

variable "runcmd" {
  description = "Additional runcmd entries (run after base setup)"
  type        = list(string)
  default     = []
}

variable "extra_cloud_config" {
  description = "Additional cloud-config YAML to append (write_files, mounts, etc.)"
  type        = string
  default     = ""
}
