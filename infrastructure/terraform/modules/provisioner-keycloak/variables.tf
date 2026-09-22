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
  description = "Path to SSH private key for bastion host (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

variable "domain" {
  description = "Domain for Keycloak (e.g., keycloak.example.com)"
  type        = string
}

variable "admin_user" {
  description = "Keycloak admin username"
  type        = string
  default     = "admin"
}

variable "admin_password" {
  description = "Keycloak admin password (auto-generated if empty)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "orchestrator_admin_email" {
  description = "Permanent realm admin email — created during provisioning because Keycloak 26 removes the bootstrap admin"
  type        = string
  default     = ""
}

variable "keycloak_admin_client_secret" {
  description = "Secret for the homelab-deploy-admin service account (deploy-time kcadm, bypasses the realm OTP requirement)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "orchestrator_admin_password" {
  description = "Permanent realm admin password (stored in the secrets backend by the deploy)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "db_password" {
  description = "PostgreSQL password (auto-generated if empty)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "db_host" {
  description = "External PostgreSQL host (leave empty to run a local postgres container)"
  type        = string
  default     = ""
}

variable "db_port" {
  description = "External PostgreSQL port"
  type        = number
  default     = 5432
}

variable "db_name" {
  description = "External PostgreSQL database name"
  type        = string
  default     = "keycloak"
}

variable "db_username" {
  description = "External PostgreSQL username"
  type        = string
  default     = "keycloak"
}

variable "realm_name" {
  description = "Name of the realm to create"
  type        = string
  default     = ""
}

variable "client_id" {
  description = "OIDC client ID to create"
  type        = string
  default     = ""
}

variable "client_redirect_uris" {
  description = "List of allowed redirect URIs for the client"
  type        = list(string)
  default     = []
}

variable "orchestrator_url" {
  description = "Orchestrator base URL for Keycloak redirect URI configuration"
  type        = string
  default     = ""
}

variable "keycloak_version" {
  description = "Keycloak version"
  type        = string
  default     = "26.7.2"
  validation {
    condition     = var.keycloak_version == null || var.keycloak_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.keycloak_version))
    error_message = "keycloak_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}
