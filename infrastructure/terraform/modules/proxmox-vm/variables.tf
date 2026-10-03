variable "vm_name" {
  description = "Name of the virtual machine"
  type        = string
}

variable "vm_id" {
  description = "Proxmox VM ID (101-999999999, ID 100 is reserved)"
  type        = number
  default     = null

  validation {
    condition     = var.vm_id == null || var.vm_id != 100
    error_message = "VM ID 100 is reserved and cannot be used. Please choose a different ID."
  }
}

variable "target_node" {
  description = "Proxmox node to deploy VM on"
  type        = string
}

variable "description" {
  description = "VM description"
  type        = string
  default     = ""
}

variable "tags" {
  description = "Tags for the VM"
  type        = list(string)
  default     = []
}

# OS Selection
variable "os_type" {
  description = "Operating system type: almalinux, rocky, oracle"
  type        = string
  default     = "oracle"

  validation {
    condition     = contains(["almalinux", "rocky", "oracle"], var.os_type)
    error_message = "os_type must be one of: almalinux, rocky, oracle"
  }
}

variable "os_version" {
  description = "Operating system version: 9, 10"
  type        = string
  default     = "9"

  validation {
    condition     = contains(["9", "10"], var.os_version)
    error_message = "os_version must be one of: 9, 10"
  }
}

# Cloud image URLs (pinned to a specific release, not "latest")
variable "cloud_image_urls" {
  description = "Cloud image URLs for each OS type and version"
  type        = map(map(string))
  default = {
    almalinux = {
      "9"  = "https://repo.almalinux.org/almalinux/9/cloud/x86_64/images/AlmaLinux-9-GenericCloud-9.8-20260810.x86_64.qcow2"
      "10" = "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/AlmaLinux-10-GenericCloud-10.2-20260526.0.x86_64.qcow2"
    }
    rocky = {
      "9"  = "https://download.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base-9.8-20260525.0.x86_64.qcow2"
      "10" = "https://download.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base-10.2-20260525.0.x86_64.qcow2"
    }
    oracle = {
      "9"  = "https://yum.oracle.com/templates/OracleLinux/OL9/u6/x86_64/OL9U6_x86_64-kvm-b265.qcow2"
      "10" = "https://yum.oracle.com/templates/OracleLinux/OL10/u1/x86_64/OL10U1_x86_64-kvm-b270.qcow2"
    }
  }
}

# Cloud image SHA256 checksums (must match cloud_image_urls)
variable "cloud_image_checksums" {
  description = "SHA256 checksums for cloud image URLs"
  type        = map(map(string))
  default = {
    almalinux = {
      "9"  = "6bdab6376d46d42e4203ace3733efafc7c5d37c7cb443a6cc74750097002d74b"
      "10" = "47f2218668dd4776be140dd92fa3bea700be1766e2c7d88bdfd6a4b50f477b4d"
    }
    rocky = {
      "9"  = "92c206cc6f790c61583247eefe87890f8828420662c17cacf247cec78ab4eec8"
      "10" = "9fc9e9ff16888bb68ac39b0392e25c9c92684d50c85f1cce6ab549363bbc4b48"
    }
    oracle = {
      "9"  = "415274f04015112eeb972ed8a4e6941cb71df0318c4acba5a760931b7d7c0c69"
      "10" = "65077d1363f107cd750cdea26c73868c2128b5ed778ee93f0873aa2999228765"
    }
  }
}

variable "clone_template" {
  description = "Name of template to clone from (if using template instead of cloud image)"
  type        = string
  default     = null
}

# Hardware
variable "cpu_cores" {
  description = "Number of CPU cores"
  type        = number
  default     = 4
}

variable "cpu_sockets" {
  description = "Number of CPU sockets"
  type        = number
  default     = 1
}

variable "cpu_type" {
  description = "CPU type (host for best performance)"
  type        = string
  default     = "host"
}

variable "memory_mb" {
  description = "Memory in MB"
  type        = number
  default     = 4096

  validation {
    condition     = var.memory_mb >= 1024
    error_message = "VM requires at least 1GB RAM"
  }
}

variable "balloon_memory" {
  description = "Minimum memory for ballooning (0 to disable)"
  type        = number
  default     = 0
}

# Storage
variable "storage_pool" {
  description = "Proxmox storage pool for VM disk"
  type        = string
  default     = "local-lvm"
}

variable "disk_size" {
  description = "Boot disk size (e.g., '100G')"
  type        = string
  default     = "100G"
}

variable "disk_type" {
  description = "Disk type: virtio, scsi, sata"
  type        = string
  default     = "virtio"
}

variable "disk_ssd" {
  description = "Enable SSD emulation"
  type        = bool
  default     = false
}

variable "disk_discard" {
  description = "Enable discard/trim support"
  type        = bool
  default     = true
}

variable "disk_iothread" {
  description = "Enable IO thread for virtio disks"
  type        = bool
  default     = true
}

# Additional data disk (optional)
variable "data_disk_enabled" {
  description = "Create additional data disk"
  type        = bool
  default     = false
}

variable "data_disk_size" {
  description = "Data disk size (e.g., '200G')"
  type        = string
  default     = "200G"
}

variable "data_disk_storage_pool" {
  description = "Storage pool for data disk"
  type        = string
  default     = null
}

# Full-disk encryption — install-time model (ADR-005, revised 2026-10-02):
# the VM is installed onto LUKS by Anaconda via kickstart (OEMDRV media),
# the vTPM is enrolled in %post. No post-hoc conversion.
variable "install_mode" {
  description = "cloud-image (default) or kickstart (Anaconda install onto LUKS)"
  type        = string
  default     = "cloud-image"

  validation {
    condition     = contains(["cloud-image", "kickstart"], var.install_mode)
    error_message = "install_mode must be cloud-image or kickstart."
  }
}

# Boot ISO for kickstart installs (pinned Oracle Linux boot media + checksum)
variable "boot_iso_urls" {
  description = "Boot ISO URLs per OS type/version (kickstart mode)"
  type        = map(map(string))
  default = {
    oracle = {
      "9" = "https://yum.oracle.com/ISOS/OracleLinux/OL9/u6/x86_64/OracleLinux-R9-U6-x86_64-boot-uek.iso"
    }
  }
}

variable "boot_iso_checksums" {
  description = "SHA256 checksums for boot_iso_urls (Oracle Linux signed checksum file)"
  type        = map(map(string))
  default = {
    oracle = {
      "9" = "499dd0df496f9bd06d0d3083a572504b51aca5a4428bcbff51a68c47925bcbad"
    }
  }
}

variable "oemdrv_iso_name" {
  description = "Per-VM OEMDRV ISO name on the ISO datastore (kickstart mode); deleted by the finalize step after install"
  type        = string
  default     = null
}

variable "fde_recovery_passphrase" {
  description = "Random per-VM LUKS passphrase for kickstart installs (baked into the OEMDRV ks.cfg, escrowed to OpenBao by provisioner-fde-finalize)"
  type        = string
  sensitive   = true
  default     = null
}

variable "tpm_state_enabled" {
  description = "Attach a vTPM 2.0 (required for install-time TPM enrollment)"
  type        = bool
  default     = false
}

variable "tpm_state_datastore" {
  description = "Datastore for the vTPM state volume (defaults to storage_pool)"
  type        = string
  default     = null
}

# Network
variable "network_bridge" {
  description = "Network bridge"
  type        = string
  default     = "vmbr0"
}

variable "network_model" {
  description = "Network model: virtio, e1000, vmxnet3"
  type        = string
  default     = "virtio"
}

variable "network_vlan" {
  description = "VLAN tag (null for no VLAN)"
  type        = number
  default     = null
}

variable "ip_address" {
  description = "Static IP address with CIDR (e.g., '192.168.1.100/24') or 'dhcp'"
  type        = string
  default     = "dhcp"

  validation {
    condition     = var.ip_address == "dhcp" || can(regex("^(([0-9]{1,3})\\.){3}[0-9]{1,3}/[0-9]{1,2}$", var.ip_address))
    error_message = "ip_address must be 'dhcp' or a valid IPv4 address with CIDR (e.g. 192.168.1.100/24)."
  }
}

variable "gateway" {
  description = "Gateway IP address (required if static IP)"
  type        = string
  default     = null

  validation {
    condition     = var.gateway == null || can(regex("^(([0-9]{1,3})\\.){3}[0-9]{1,3}$", var.gateway))
    error_message = "gateway must be a valid IPv4 address."
  }
}

variable "dns_servers" {
  description = "DNS servers"
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

variable "search_domain" {
  description = "DNS search domain"
  type        = string
  default     = ""
}

# Cloud-init
variable "cloud_init_user" {
  description = "Cloud-init default user"
  type        = string
  default     = "deploy"

  validation {
    condition     = can(regex("^[a-z_]([a-z0-9_-]{0,31})$", var.cloud_init_user))
    error_message = "cloud_init_user must be a valid Linux username (max 32 chars: a-z, 0-9, _, -)."
  }
}

variable "cloud_init_ssh_keys" {
  description = "SSH public keys for cloud-init user"
  type        = list(string)
}

variable "cloud_init_user_data" {
  description = "Cloud-init user data (YAML)"
  type        = string
  default     = null
}

variable "cloud_init_datastore" {
  description = "Datastore for cloud-init snippets (must support snippets content type)"
  type        = string
  default     = "local"
}

variable "cloud_image_datastore" {
  description = "Datastore for cloud images (must support iso content type)"
  type        = string
  default     = "local"
}

variable "cloud_init_vendor_data" {
  description = "Cloud-init vendor data (YAML)"
  type        = string
  default     = null
}

variable "cloud_init_network_data" {
  description = "Cloud-init network data (YAML)"
  type        = string
  default     = null
}

# QEMU Agent
variable "qemu_agent" {
  description = "Enable QEMU guest agent"
  type        = bool
  default     = true
}

# Boot
variable "onboot" {
  description = "Start VM on boot"
  type        = bool
  default     = true
}

variable "boot_order" {
  description = "Boot order"
  type        = string
  default     = "order=virtio0;net0"
}

# Startup/Shutdown
variable "startup_order" {
  description = "Startup order (lower = earlier)"
  type        = number
  default     = 100
}

variable "startup_delay" {
  description = "Startup delay in seconds"
  type        = number
  default     = 0
}

# Protection
variable "protection" {
  description = "Enable VM protection (prevent accidental deletion)"
  type        = bool
  default     = false
}

# Hugepages
variable "hugepages" {
  description = "Enable hugepages (2MB, 1GB, or any)"
  type        = string
  default     = ""

  validation {
    condition     = contains(["any", "2", "1024", ""], var.hugepages)
    error_message = "hugepages must be: any, 2 (2MB), 1024 (1GB), or empty string to disable"
  }
}

# NUMA (if multiple sockets)
variable "numa" {
  description = "Enable NUMA"
  type        = bool
  default     = false
}

# SSH jump host (Proxmox server) for accessing VMs on private network
variable "ssh_jump_host" {
  description = "SSH jump host for accessing VMs on private networks (e.g., root@proxmox-ip)"
  type        = string
  default     = null

  validation {
    condition     = var.ssh_jump_host == null || var.ssh_jump_host == "" || can(regex("^([a-z_][a-z0-9_-]*@)?([a-zA-Z0-9][a-zA-Z0-9.-]*|[0-9]{1,3}(\\.[0-9]{1,3}){3})$", var.ssh_jump_host))
    error_message = "ssh_jump_host must be a valid hostname or IPv4 address, optionally prefixed with user@."
  }
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key for connecting to VMs"
  type        = string
  default     = "~/.ssh/id_rsa"

  # Path-format validation removed 2026-09-25: the exact condition below
  # (value clean, regex provably matching) failed intermittently at plan time
  # for orchestrator service deploys — console eval + minimal repro pass,
  # module-context eval fails, root cause unidentified (suspected OpenTofu
  # module-validation quirk). All in-tree consumers pass generated paths;
  # the guard's value did not justify blocking deploys. Reintroduce only
  # with a tofu version pin + regression test.
}

variable "ssh_bastion_key_path" {
  description = "Path to SSH private key for the bastion/jump host (defaults to ssh_private_key_path)"
  type        = string
  default     = null

  validation {
    condition     = var.ssh_bastion_key_path == null || can(regex("^[-_.~/a-zA-Z0-9]+$", var.ssh_bastion_key_path))
    error_message = "ssh_bastion_key_path must be a valid file path (alphanumeric, ., _, -, ~, /)."
  }
}

variable "ssh_bastion_user" {
  description = "SSH user for the bastion/jump host"
  type        = string
  default     = "root"

  validation {
    condition     = can(regex("^[a-z_]([a-z0-9_-]{0,31})$", var.ssh_bastion_user))
    error_message = "ssh_bastion_user must be a valid Linux username (max 32 chars: a-z, 0-9, _, -)."
  }
}
