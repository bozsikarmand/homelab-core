variable "hostname" {
  description = "VM hostname"
  type        = string
  default     = "homelab-postgresql-ha"
}

variable "domain" {
  description = "Domain suffix for the VM FQDN"
  type        = string
  default     = "local"
}

variable "ssh_authorized_keys" {
  description = "SSH public keys for the deploy user"
  type        = list(string)
  default     = []
}
