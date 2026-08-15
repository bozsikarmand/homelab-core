variable "ssh_host" {
  description = "SSH host to connect to"
  type        = string
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key"
  type        = string
}

variable "bastion_host" {
  description = "Bastion/jump host for SSH"
  type        = string
  default     = ""
}

variable "bastion_user" {
  description = "Bastion SSH user"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to bastion SSH private key"
  type        = string
  default     = ""
}

variable "docs_repo_url" {
  description = "Git URL of the documentation repository"
  type        = string
}

variable "docs_branch" {
  description = "Git branch to deploy"
  type        = string
  default     = "main"
}

variable "docs_domain" {
  description = "Domain for the docs site"
  type        = string
  default     = ""
}

variable "node_version" {
  description = "Node.js version to install"
  type        = string
  default     = "22"
  validation {
    condition     = var.node_version == null || var.node_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.node_version))
    error_message = "node_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}
