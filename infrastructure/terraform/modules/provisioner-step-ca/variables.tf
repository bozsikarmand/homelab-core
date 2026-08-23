variable "ssh_host" {
  description = "SSH host IP address"
  type        = string
}

variable "ssh_user" {
  description = "SSH username"
  type        = string
  default     = "deploy"
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key"
  type        = string
}

variable "ssh_port" {
  description = "SSH port"
  type        = number
  default     = 22
}

variable "bastion_host" {
  description = "SSH bastion/jump host"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "SSH user for the bastion"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for the bastion"
  type        = string
  default     = null
}

variable "ca_password" {
  description = "Password protecting the CA key"
  type        = string
  sensitive   = true
  default     = ""
}

variable "provisioner_password" {
  description = "Password for the JWK provisioner"
  type        = string
  sensitive   = true
  default     = ""
}

variable "domain" {
  description = "Domain suffix for the CA hostname"
  type        = string
  default     = "local"
}
