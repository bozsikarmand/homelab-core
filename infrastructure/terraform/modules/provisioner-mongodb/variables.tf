variable "vm_ip" {
  description = "IP address of the MongoDB VM"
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

variable "mongodb_version" {
  type    = string
  default = "8.0"
}

variable "root_password" {
  type      = string
  sensitive = true
}

variable "depends_on_resource" {
  description = "Resource to depend on (VM creation)"
  type        = any
  default     = null
}
