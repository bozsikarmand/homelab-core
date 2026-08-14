variable "hostname" {
  description = "VM hostname (RFC 1123 label)"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.hostname)) && length(var.hostname) <= 63
    error_message = "hostname must be a valid RFC 1123 label (lowercase alphanumeric plus hyphens, max 63 chars)."
  }
}

variable "username" {
  description = "Deploy user name"
  type        = string
  default     = "deploy"

  validation {
    condition     = can(regex("^[a-z_]([a-z0-9_-]{0,31})$", var.username))
    error_message = "username must be a valid Linux username (max 32 chars: a-z, 0-9, _, -)."
  }
}

variable "ssh_authorized_keys" {
  description = "SSH public keys for the deploy user"
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for key in var.ssh_authorized_keys : can(regex("^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519|sk-ecdsa-sha2-nistp(256|384|521))\\s+[A-Za-z0-9+/]+=*", key))
    ])
    error_message = "Each SSH authorized key must be a valid public key starting with a recognized algorithm (ssh-rsa, ssh-ed25519, ecdsa-sha2-*, sk-*)."
  }
}

variable "password_hash" {
  description = "Optional password hash for the deploy user (enables SSH password auth)"
  type        = string
  default     = null

  validation {
    condition     = var.password_hash == null || can(regex("^\\$[0-9a-zA-Z./$]+$", var.password_hash))
    error_message = "password_hash must be a non-empty password hash starting with '$' (e.g. $y$, $6$)."
  }
}

variable "packages" {
  description = "Additional packages to install via cloud-init"
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for pkg in var.packages : can(regex("^[a-z0-9][a-z0-9._+-]*$", pkg))
    ])
    error_message = "Each package name must be a valid lowercase package name (alphanumeric, ., _, +, -)."
  }
}

variable "runcmd" {
  description = "Additional runcmd entries (run after base setup)"
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for cmd in var.runcmd : !can(regex("\n", cmd)) && length(cmd) <= 2048 && trimspace(cmd) == cmd
    ])
    error_message = "Each runcmd entry must be a single line (no newlines, no leading/trailing whitespace, max 2048 chars)."
  }
}
