variable "ssh_host" {
  description = "VM IP address or hostname for SSH"
  type        = string
}

variable "ssh_user" {
  description = "SSH user for connecting to the VM"
  type        = string
  default     = "deploy"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]*$", var.ssh_user))
    error_message = "ssh_user must be a valid Linux username."
  }
}

variable "ssh_port" {
  description = "SSH port for connecting to the VM"
  type        = number
  default     = 22
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key for connecting to the VM"
  type        = string
}

variable "bastion_host" {
  description = "SSH jump/bastion host for reaching the VM (null when directly reachable)"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "SSH user for the bastion host"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "SSH private key for the bastion (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

variable "proxmox_host" {
  description = "Proxmox host address for host-side steps (boot flip / reboot)"
  type        = string
}

variable "proxmox_ssh_user" {
  description = "SSH user on the Proxmox host"
  type        = string
  default     = "root"
}

variable "proxmox_ssh_key_path" {
  description = "SSH private key for the Proxmox host (defaults to ssh_private_key_path)"
  type        = string
  default     = null
}

variable "vm_id" {
  description = "Proxmox VM ID — used by the host-side steps"
  type        = number
}

variable "vm_name" {
  description = "VM name used for the OpenBao escrow path orchestrator/infra/fde/<vm_name>"
  type        = string
  default     = ""

  validation {
    condition     = var.vm_name == "" || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.vm_name))
    error_message = "vm_name must be a valid RFC 1123 label (lowercase alphanumeric plus hyphens, max 63)."
  }
}

variable "oemdrv_iso" {
  description = "Full Proxmox volume id of the per-VM OEMDRV ISO (e.g. local:iso/<vm>-oemdrv.iso); ejected and freed after install"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9_-]+:iso/[A-Za-z0-9._-]+$", var.oemdrv_iso))
    error_message = "oemdrv_iso must look like local:iso/<name>.iso."
  }
}

variable "recovery_passphrase" {
  description = "Random per-VM LUKS recovery passphrase (break-glass, stored by the caller in OpenBao)"
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.recovery_passphrase) >= 32
    error_message = "recovery_passphrase must be at least 32 characters (high-entropy random)."
  }
}

variable "openbao_addr" {
  description = "OpenBao URL reachable from the terraform runner (e.g. https://192.168.100.101:8200); empty = skip key escrow"
  type        = string
  default     = ""
}

variable "openbao_token_ssh_target" {
  description = "SSH target used to read the OpenBao root token from init-output.json (e.g. deploy@192.168.100.101)"
  type        = string
  default     = ""

  validation {
    condition     = var.openbao_token_ssh_target == "" || can(regex("^[a-z_][a-z0-9_-]*@[a-zA-Z0-9_.-]+$", var.openbao_token_ssh_target))
    error_message = "openbao_token_ssh_target must look like deploy@192.168.100.101."
  }
}
