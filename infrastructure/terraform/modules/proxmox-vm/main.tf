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
  cloud_image_url = var.clone_template == null && var.install_mode == "cloud-image" ? var.cloud_image_urls[var.os_type][var.os_version] : null

  # Determine cloud image checksum (null for images without a published checksum)
  cloud_image_checksum = local.cloud_image_url != null ? var.cloud_image_checksums[var.os_type][var.os_version] : null

  # Generate filename from URL - keep the original extension so Proxmox can detect
  # the source image format correctly during import (qcow2 images are converted to
  # raw by the disk file_format setting below).
  cloud_image_filename = local.cloud_image_url != null ? basename(local.cloud_image_url) : null

  # Boot ISO for kickstart installs
  boot_iso_url      = var.install_mode == "kickstart" ? var.boot_iso_urls[var.os_type][var.os_version] : null
  boot_iso_checksum = var.install_mode == "kickstart" ? var.boot_iso_checksums[var.os_type][var.os_version] : null
  boot_iso_filename = local.boot_iso_url != null ? basename(local.boot_iso_url) : null

  # Data disk storage pool defaults to main storage pool
  data_disk_storage = var.data_disk_storage_pool != null ? var.data_disk_storage_pool : var.storage_pool

  # Host-side media steps (ensure ISO / OEMDRV build / install start) run in
  # the chain context (bootstrap VM), where ssh_jump_host is NOT set: the
  # Proxmox host is directly reachable at its LAN address, and the deploy key
  # (ssh_private_key_path) is authorized for root there. ssh_jump_host wins
  # when set (workstation-side applies).
  media_proxmox_host = var.ssh_jump_host != null && var.ssh_jump_host != "" ? var.ssh_jump_host : "192.168.1.156"
  media_proxmox_key  = var.ssh_bastion_key_path != null ? var.ssh_bastion_key_path : var.ssh_private_key_path

  # Network configuration for cloud-init
  ip_config = var.ip_address == "dhcp" ? "ip=dhcp" : "ip=${var.ip_address}${var.gateway != null ? ",gw=${var.gateway}" : ""}"

  # Cloud-init snippet filename
  cloud_init_user_data_filename = var.cloud_init_user_data != null ? "${var.vm_name}-cloud-init.yaml" : null
}

# Download cloud image if not using template (cloud-image mode only)
resource "proxmox_download_file" "cloud_image" {
  count = var.clone_template == null && var.install_mode == "cloud-image" ? 1 : 0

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

# Ensure the OS boot ISO exists on the host ISO datastore. Host-side (not the
# provider's download_file) so curl/sha256 errors are visible and a stalled
# download cannot block the apply invisibly (observed 2026-10-03).
resource "null_resource" "ensure_iso" {
  count = var.install_mode == "kickstart" ? 1 : 0

  triggers = {
    iso_name = local.boot_iso_filename
  }

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-ensure-iso.sh"
    environment = {
      ISO_NAME         = local.boot_iso_filename
      ISO_URL          = local.boot_iso_url
      ISO_SHA256       = local.boot_iso_checksum
      PROXMOX_HOST     = local.media_proxmox_host
      PROXMOX_USER     = var.ssh_bastion_user
      PROXMOX_KEY_PATH = local.media_proxmox_key
    }
  }
}

# Build the per-VM OEMDRV ISO (ks.cfg with the LUKS passphrase) on the Proxmox
# host BEFORE the VM is created, so the installer finds it at first boot.
resource "null_resource" "build_oemdrv" {
  count = var.install_mode == "kickstart" ? 1 : 0

  triggers = {
    vm_name    = var.vm_name
    ip_address = var.ip_address
    gateway    = var.gateway != null ? var.gateway : ""
    iso_name   = var.oemdrv_iso_name
    passphrase = sha256(var.fde_recovery_passphrase != null ? var.fde_recovery_passphrase : "unset")
  }

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-build-oemdrv.sh"
    environment = {
      FDE_VM_NAME        = var.vm_name
      FDE_IP_CIDR        = var.ip_address
      FDE_GATEWAY        = var.gateway != null ? var.gateway : ""
      FDE_DNS            = join(",", var.dns_servers)
      FDE_ISO_NAME       = var.oemdrv_iso_name
      FDE_PASSPHRASE_B64 = var.fde_recovery_passphrase != null ? base64encode(var.fde_recovery_passphrase) : ""
      PROXMOX_HOST       = local.media_proxmox_host
      PROXMOX_USER       = var.ssh_bastion_user
      PROXMOX_KEY_PATH   = local.media_proxmox_key
    }
  }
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

# Create the VM. In kickstart mode it is created STOPPED — the start_install
# step attaches the installer ISO + OEMDRV, sets the boot order and starts it.
resource "proxmox_virtual_environment_vm" "vm" {
  name        = var.vm_name
  node_name   = var.target_node
  vm_id       = var.vm_id
  description = var.description
  tags        = var.tags

  # Clone from template or use cloud image (cloud-image mode only)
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

  # Boot disk (kickstart mode: blank disk for Anaconda; cloud-image: imported)
  disk {
    datastore_id = var.storage_pool
    interface    = "${var.disk_type}0"
    size         = tonumber(replace(var.disk_size, "G", ""))
    file_format  = "raw"
    ssd          = var.disk_ssd
    discard      = var.disk_discard ? "on" : "ignore"
    iothread     = var.disk_iothread

    # Use cloud image if not cloning (cloud-image mode only)
    import_from = var.clone_template == null && var.install_mode == "cloud-image" ? proxmox_download_file.cloud_image[0].id : null
  }

  # Data disk (optional)
  dynamic "disk" {
    for_each = var.data_disk_enabled ? [1] : []
    content {
      datastore_id = local.data_disk_storage
      interface    = "${var.disk_type}1"
      size         = tonumber(replace(var.data_disk_size, "G", ""))
      file_format  = "raw"
      ssd          = var.disk_ssd
      discard      = var.disk_discard ? "on" : "ignore"
      iothread     = var.disk_iothread
    }
  }

  # vTPM 2.0 (install-time TPM enrollment needs it attached before first boot)
  dynamic "tpm_state" {
    for_each = var.tpm_state_enabled ? [1] : []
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

  # Serial console (for install/boot debugging)
  serial_device {
    device = "socket"
  }

  # Boot settings — kickstart mode starts stopped
  on_boot    = var.onboot
  started    = var.install_mode == "kickstart" ? false : true
  boot_order = var.install_mode == "kickstart" ? ["virtio0", "ide0", "net0"] : ["virtio0", "net0"]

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
      # Boot order is owned by the kickstart host scripts: pre-install it
      # points at the installer media (ide0), after finalize at the disk
      # only — a plan-time value would fight that lifecycle (observed:
      # 'invalid bootorder: device ide0 does not exist' on re-apply)
      boot_order,
      # 'started' is owned by the same lifecycle: the module creates kickstart
      # VMs STOPPED and the host scripts start them; a later apply must never
      # stop a running VM (observed live: the resume run's openbao apply
      # changed started=false -> STOPPED VM 101 mid-deploy)
      started,
    ]
  }
}

# Kickstart mode: attach installer ISO (ide2) + OEMDRV (ide3), boot from the
# ISO and start the VM. Runs on the Proxmox host via SSH (the provider
# supports only one cdrom, hence the host-side step).
resource "null_resource" "start_install" {
  count = var.install_mode == "kickstart" ? 1 : 0

  depends_on = [null_resource.build_oemdrv, null_resource.ensure_iso, proxmox_virtual_environment_vm.vm]

  triggers = {
    vm_id = proxmox_virtual_environment_vm.vm.id
  }

  provisioner "local-exec" {
    command = "${path.module}/scripts/host-start-install.sh"
    environment = {
      FDE_VM_ID        = tostring(proxmox_virtual_environment_vm.vm.vm_id)
      BOOT_ISO_PATH    = "${var.cloud_image_datastore}:iso/${local.boot_iso_filename}"
      OEMDRV_PATH      = "${var.cloud_image_datastore}:iso/${var.oemdrv_iso_name}"
      PROXMOX_HOST     = local.media_proxmox_host
      PROXMOX_USER     = var.ssh_bastion_user
      PROXMOX_KEY_PATH = local.media_proxmox_key
    }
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
      # kickstart install takes 10-20 min before SSH comes up
      SSH_WAIT_ATTEMPTS = var.install_mode == "kickstart" ? "420" : "60"
    }
  }
}

locals {
  # Get VM IP address
  vm_ip = var.ip_address == "dhcp" ? proxmox_virtual_environment_vm.vm.ipv4_addresses[1][0] : split("/", var.ip_address)[0]
}
