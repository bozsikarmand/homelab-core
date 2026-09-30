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

variable "gitlab_url" {
  description = "GitLab CE URL for runner registration"
  type        = string
}

variable "runner_token" {
  description = "GitLab Runner authentication token"
  type        = string
  sensitive   = true
}

variable "runner_description" {
  description = "Description for the runner"
  type        = string
  default     = "homelab-orchestrator-runner"
}

variable "runner_tags" {
  description = "Comma-separated tags for the runner"
  type        = string
  default     = "homelab,podman,ci"
}

variable "runner_run_untagged" {
  description = "Whether this runner picks up untagged jobs. The dedicated build runner sets this to false so it only ever runs build-tagged jobs."
  type        = bool
  default     = true
}

variable "runner_version" {
  description = "GitLab Runner version (default: latest stable)"
  type        = string
  default     = ""
  validation {
    condition     = var.runner_version == null || var.runner_version == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.runner_version))
    error_message = "runner_version must be a valid image version tag (alphanumeric, ., _, -)."
  }
}

variable "docker_default_image" {
  description = "Default Docker image for CI jobs"
  type        = string
  default     = "alpine:latest"
}

variable "podman_socket_path" {
  description = "Path to rootless Podman socket"
  type        = string
  default     = "/run/user/1000/podman/podman.sock"
}
