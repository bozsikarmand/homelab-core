terraform {
  required_version = ">= 1.5.0"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.0"
    }
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.111.1"
    }
  }
}

locals {
  # Determine cloud image URL based on OS type and version
  cloud_image_url = var.clone_template == null ? var.cloud_image_urls[var.os_type][var.os_version] : null

  # Determine cloud image checksum (null for images without a published checksum)
  cloud_image_checksum = var.clone_template == null ? var.cloud_image_checksums[var.os_type][var.os_version] : null

  # Generate filename from URL - keep the original extension so Proxmox can detect
  # the source image format correctly during import (qcow2 images are converted to
  # raw by the disk file_format setting below).
  cloud_image_filename = local.cloud_image_url != null ? basename(local.cloud_image_url) : null

  # Data disk storage pool defaults to main storage pool
  data_disk_storage = var.data_disk_storage_pool != null ? var.data_disk_storage_pool : var.storage_pool

  # FDE boot disk size defaults to the main disk size
  fde_disk_size = var.fde_disk_size != null ? var.fde_disk_size : var.disk_size

  # Guest kernel device prefixes per disk bus (index 0 = a, 1 = b)
  disk_prefix = {
    virtio = "vd"
    scsi   = "sd"
    sata   = "sd"
  }

  # Network configuration for cloud-init
  ip_config = var.ip_address == "dhcp" ? "ip=dhcp" : "ip=${var.ip_address}${var.gateway != null ? ",gw=${var.gateway}" : ""}"

  # Cloud-init snippet filename
  cloud_init_user_data_filename = var.cloud_init_user_data != null ? "${var.vm_name}-cloud-init.yaml" : null
}

# Download cloud image if not using template
resource "proxmox_download_file" "cloud_image" {
  count = var.clone_template == null ? 1 : 0

  content_type = "import"
  datastore_id = var.cloud_image_datastore
  node_name    = var.target_node
  url          = local.cloud_image_url
  file_name    = local.cloud_image_filename
  checksum     = local.cloud_image_checksum

  overwrite               = false
  overwrite_unmanaged     = true
  checksum_algorithm      = local.cloud_image_checksum != null ? "sha256" : null
  decompression_algorithm = null
}

# Upload cloud-init user data as snippet
resource "proxmox_virtual_environment_file" "cloud_init_user_data" {
  count = var.cloud_init_user_data != null ? 1 : 0

  content_type = "snippets"
  datastore_id = var.cloud_init_datastore
  node_name    = var.target_node

  source_raw {
    data      = var.cloud_init_user_data
    file_name = local.cloud_init_user_data_filename
  }
}

# Create the VM
resource "proxmox_virtual_environment_vm" "vm" {
  name        = var.vm_name
  node_name   = var.target_node
  vm_id       = var.vm_id
  description = var.description
  tags        = var.tags

  # Clone from template or use cloud image
  dynamic "clone" {
    for_each = var.clone_template != null ? [1] : []
    content {
      vm_id = var.clone_template
      full  = true
    }
  }

  # Machine type
  machine = "q35"
  bios    = "ovmf"

  # CPU
  cpu {
    cores   = var.cpu_cores
    sockets = var.cpu_sockets
    type    = var.cpu_type
    numa    = var.numa
  }

  # Memory
  memory {
    dedicated = var.memory_mb
    floating  = var.balloon_memory
    hugepages = var.hugepages != "" ? var.hugepages : null
  }

  # EFI disk
  efi_disk {
    datastore_id      = var.storage_pool
    type              = "4m"
    pre_enrolled_keys = false
  }

  # Boot disk
  disk {
    datastore_id = var.storage_pool
    interface    = "${var.disk_type}0"
    size         = tonumber(replace(var.disk_size, "G", ""))
    file_format  = "raw"
    ssd          = var.disk_ssd
    discard      = var.disk_discard ? "on" : "ignore"
    iothread     = var.disk_iothread

    # Use cloud image if not cloning
    import_from = var.clone_template == null ? proxmox_download_file.cloud_image[0].id : null
  }

  # Data disk (optional) — index 1 normally, shifted to 2 when the FDE boot
  # disk occupies index 1 (see ADR-005)
  dynamic "disk" {
    for_each = var.data_disk_enabled ? [1] : []
    content {
      datastore_id = local.data_disk_storage
      interface    = "${var.disk_type}${var.fde_enabled ? 2 : 1}"
      size         = tonumber(replace(var.data_disk_size, "G", ""))
      file_format  = "raw"
      ssd          = var.disk_ssd
      discard      = var.disk_discard ? "on" : "ignore"
      iothread     = var.disk_iothread
    }
  }

  # FDE boot disk (optional) — receives the LUKS root copy (see ADR-005)
  dynamic "disk" {
    for_each = var.fde_enabled ? [1] : []
    content {
      datastore_id = var.storage_pool
      interface    = "${var.disk_type}1"
      size         = tonumber(replace(local.fde_disk_size, "G", ""))
      file_format  = "raw"
      ssd          = var.disk_ssd
      discard      = var.disk_discard ? "on" : "ignore"
      iothread     = var.disk_iothread
    }
  }

  # vTPM 2.0 state (required for TPM-bound LUKS unlock)
  dynamic "tpm_state" {
    for_each = var.fde_enabled ? [1] : []
    content {
      datastore_id = var.tpm_state_datastore != null ? var.tpm_state_datastore : var.storage_pool
      version      = "v2.0"
    }
  }

  # Network
  network_device {
    bridge  = var.network_bridge
    model   = var.network_model
    vlan_id = var.network_vlan
  }

  # Cloud-init drive
  initialization {
    datastore_id = var.storage_pool

    # Only use user_account when NOT using custom user_data
    # Custom user_data handles user creation properly
    dynamic "user_account" {
      for_each = var.cloud_init_user_data == null ? [1] : []
      content {
        username = var.cloud_init_user
        keys     = var.cloud_init_ssh_keys
      }
    }

    ip_config {
      ipv4 {
        address = var.ip_address == "dhcp" ? "dhcp" : var.ip_address
        gateway = var.ip_address != "dhcp" ? var.gateway : null
      }
    }

    dns {
      servers = var.dns_servers
      domain  = var.search_domain != "" ? var.search_domain : null
    }

    user_data_file_id   = var.cloud_init_user_data != null ? proxmox_virtual_environment_file.cloud_init_user_data[0].id : null
    vendor_data_file_id = var.cloud_init_vendor_data
  }

  # QEMU agent
  agent {
    enabled = var.qemu_agent
  }

  # Operating system type hint
  operating_system {
    type = "l26" # Linux 2.6+ kernel
  }

  # VGA
  vga {
    type = "virtio"
  }

  # Serial console (for cloud-init debugging)
  serial_device {
    device = "socket"
  }

  # Boot settings
  on_boot    = var.onboot
  started    = true
  boot_order = ["virtio0", "net0"]

  # Startup behavior
  startup {
    order      = var.startup_order
    up_delay   = var.startup_delay
    down_delay = 0
  }

  # Protection
  protection = var.protection

  # Timeouts
  timeout_create      = 1800 # 30 minutes
  timeout_clone       = 1800
  timeout_reboot      = 600
  timeout_shutdown_vm = 600
  timeout_start_vm    = 600
  timeout_stop_vm     = 600

  lifecycle {
    ignore_changes = [
      # Ignore changes to network device MAC address
      network_device[0].mac_address,
      # Ignore cloud-init changes after creation
      initialization[0].user_data_file_id,
      initialization[0].vendor_data_file_id,
    ]
  }
}

# Wait for VM to be ready
resource "null_resource" "wait_for_vm" {
  depends_on = [proxmox_virtual_environment_vm.vm]

  provisioner "local-exec" {
    command = "${path.module}/scripts/wait-for-ssh.sh"
    environment = {
      SSH_USER             = var.cloud_init_user
      VM_IP                = local.vm_ip
      SSH_PRIVATE_KEY_PATH = var.ssh_private_key_path
      SSH_JUMP_HOST        = var.ssh_jump_host != null ? var.ssh_jump_host : ""
      SSH_BASTION_USER     = var.ssh_bastion_user
      SSH_BASTION_KEY_PATH = var.ssh_bastion_key_path != null ? var.ssh_bastion_key_path : var.ssh_private_key_path
    }
  }
}

locals {
  # Get VM IP address
  vm_ip = var.ip_address == "dhcp" ? proxmox_virtual_environment_vm.vm.ipv4_addresses[1][0] : split("/", var.ip_address)[0]
}
