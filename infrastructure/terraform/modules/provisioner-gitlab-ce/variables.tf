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
  description = "Bastion host for SSH jump"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "Bastion SSH user"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host"
  type        = string
  default     = null
}

variable "domain" {
  description = "Public domain for GitLab CE (e.g., gitlab.example.com)"
  type        = string
}

variable "registry_domain" {
  description = "Public domain for GitLab Container Registry (e.g., registry.gitlab.example.com)"
  type        = string
}

variable "admin_password" {
  description = "Initial GitLab root password (legacy: prefer rendered file)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "admin_password_file" {
  description = "Path to rendered OpenBao Agent admin password file"
  type        = string
  default     = "/var/lib/openbao-agent/rendered/admin-password"
}

variable "admin_email" {
  description = "GitLab root email address"
  type        = string
}

variable "gitlab_version" {
  description = "GitLab CE Docker image tag"
  type        = string
  default     = "latest"
  validation {
    condition     = var.gitlab_version == null || var.gitlab_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.gitlab_version))
    error_message = "gitlab_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "ssh_shell_port" {
  description = "Host port mapped to GitLab SSH (container 22)"
  type        = number
  default     = 2222
}

variable "web_host_port" {
  description = "Host port mapped to GitLab HTTP (container 80)"
  type        = number
  default     = 8080
}

variable "registry_host_port" {
  description = "Host port mapped to GitLab Registry (container 5050)"
  type        = number
  default     = 5050
}

variable "keycloak_issuer_url" {
  description = "Keycloak OIDC issuer URL"
  type        = string
  default     = ""
}

variable "keycloak_client_id" {
  description = "Keycloak OIDC client ID"
  type        = string
  default     = "gitlab-ce"
}

variable "keycloak_client_secret" {
  description = "Keycloak OIDC client secret (legacy: prefer rendered file)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "keycloak_client_secret_file" {
  description = "Path to rendered OpenBao Agent Keycloak client secret file"
  type        = string
  default     = "/var/lib/openbao-agent/rendered/keycloak-client-secret"
}

variable "smtp_host" {
  description = "SMTP server hostname"
  type        = string
  default     = ""
}

variable "smtp_port" {
  description = "SMTP server port"
  type        = number
  default     = 587
}

variable "smtp_user" {
  description = "SMTP username"
  type        = string
  default     = ""
}

variable "smtp_password" {
  description = "SMTP password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "smtp_domain" {
  description = "SMTP domain"
  type        = string
  default     = ""
}

variable "backup_retention_days" {
  description = "Number of days to retain local GitLab backups"
  type        = number
  default     = 7
}

variable "restic_repository" {
  description = "Restic repository URL for offsite backups (optional)"
  type        = string
  default     = ""
}

variable "restic_password" {
  description = "Restic repository password (optional)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "restic_aws_access_key_id" {
  description = "AWS access key ID for Restic S3 backend (optional)"
  type        = string
  default     = ""
}

variable "restic_aws_secret_access_key" {
  description = "AWS secret access key for Restic S3 backend (optional)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "registry_certs_dir" {
  description = "Bootstrap-side directory holding registry.crt and registry.key (issued by deploy-from-bootstrap via step-ca BEFORE the install); empty = skip the cert upload"
  type        = string
  default     = ""
}
