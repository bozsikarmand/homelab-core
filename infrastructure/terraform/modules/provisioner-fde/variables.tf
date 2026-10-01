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
  description = "SSH jump/bastion host (the Proxmox host) for reaching the VM"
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
  description = "Proxmox host address for host-side steps (disk wipe). Usually the same as bastion_host."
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
  description = "Proxmox VM ID — used by the host-side wipe step"
  type        = number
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

variable "fde_target_disk" {
  description = "Guest device of the FDE boot disk created by proxmox-vm (fde_enabled)"
  type        = string
  default     = "/dev/vdb"
}

variable "fde_boot_interface" {
  description = "Proxmox disk interface of the FDE boot disk (used for the post-conversion boot-order flip)"
  type        = string
  default     = "virtio1"

  validation {
    condition     = can(regex("^[a-z]+[0-9]+$", var.fde_boot_interface))
    error_message = "fde_boot_interface must look like virtio1/scsi1/sata1."
  }
}

# Recovery-key escrow (optional). When openbao_addr is set, the recovery
# passphrase is stored to OpenBao (orchestrator/infra/fde/<vm_name>) after
# the first verified encrypted boot. BWS is the operator-side break-glass
# copy (scripts/fde-keys.sh in homelab-orchestrator).
variable "vm_name" {
  description = "VM name used for the OpenBao escrow path orchestrator/infra/fde/<vm_name>"
  type        = string
  default     = ""

  validation {
    condition     = var.vm_name == "" || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.vm_name))
    error_message = "vm_name must be a valid RFC 1123 label (lowercase alphanumeric plus hyphens, max 63)."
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

variable "original_boot_interface" {
  description = "Proxmox disk interface of the original cloud-image boot disk (wiped after verified conversion)"
  type        = string
  default     = "virtio0"

  validation {
    condition     = can(regex("^[a-z]+[0-9]+$", var.original_boot_interface))
    error_message = "original_boot_interface must look like virtio0/scsi0/sata0."
  }
}

variable "tpm2_pcrs" {
  description = <<-EOT
    PCR list for the TPM2 enrollment. Default: empty (no PCR binding).
    Measured on this stack (OVMF + swtpm, Secure Boot disabled): PCR 7 is NOT
    a constant — OVMF measures boot-entry state into it, so a PCR-7-bound seal
    breaks (EPERM at unseal) whenever the EFI boot order/entries change, which
    is exactly what the conversion does. Without PCRs the seal reduces to vTPM
    possession — the documented security boundary here until Secure Boot +
    systemd-pcrlock land (see ADR-005).
  EOT
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^[0-9]+(,[0-9]+)*$|^$", var.tpm2_pcrs))
    error_message = "tpm2_pcrs must be a comma-separated list of PCR indices (empty = no PCR binding)."
  }
}
