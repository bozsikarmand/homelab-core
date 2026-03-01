terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = ">= 0.70.0"
    }
  }
}

locals {
  # Determine cloud image URL based on OS type and version
  cloud_image_url = var.clone_template == null ? var.cloud_image_urls[var.os_type][var.os_version] : null

  # Generate filename from URL - change .qcow2 to .img for Proxmox compatibility
  cloud_image_filename = local.cloud_image_url != null ? replace(basename(local.cloud_image_url), ".qcow2", ".img") : null

  # Data disk storage pool defaults to main storage pool
  data_disk_storage = var.data_disk_storage_pool != null ? var.data_disk_storage_pool : var.storage_pool

  # Network configuration for cloud-init
  ip_config = var.ip_address == "dhcp" ? "ip=dhcp" : "ip=${var.ip_address}${var.gateway != null ? ",gw=${var.gateway}" : ""}"

  # Cloud-init snippet filename
  cloud_init_user_data_filename = var.cloud_init_user_data != null ? "${var.vm_name}-cloud-init.yaml" : null
}

# Download cloud image if not using template
resource "proxmox_virtual_environment_download_file" "cloud_image" {
  count = var.clone_template == null ? 1 : 0

  content_type = "iso"
  datastore_id = var.cloud_image_datastore
  node_name    = var.target_node
  url          = local.cloud_image_url
  file_name    = local.cloud_image_filename

  overwrite               = false
  overwrite_unmanaged     = true
  checksum_algorithm      = null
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
    file_id = var.clone_template == null ? proxmox_virtual_environment_download_file.cloud_image[0].id : null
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
    command = <<-EOT
      echo "Waiting for VM ${var.vm_name} to be ready..."
      # Bootstrap phase: Use StrictHostKeyChecking=no to handle freshly created VMs
      # This is safe because we're only waiting for SSH availability, not doing sensitive operations
      # Production SSH access should use proper known_hosts verification
      SSH_OPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o BatchMode=yes -i ${var.ssh_private_key_path}"

      %{if var.ssh_jump_host != null}
      # Use ProxyCommand for bastion host
      BASTION_KEY="${coalesce(var.ssh_bastion_key_path, var.ssh_private_key_path)}"
      PROXY_CMD="-o ProxyCommand=\"ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i $BASTION_KEY -W %h:%p ${var.ssh_bastion_user}@${var.ssh_jump_host}\""
      %{else}
      PROXY_CMD=""
      %{endif}

      for i in $(seq 1 60); do
        if [ $i -le 55 ]; then
          # Suppress errors during normal attempts
          if eval ssh $SSH_OPTS $PROXY_CMD '${var.cloud_init_user}'@'${local.vm_ip}' 'echo ready' 2>/dev/null; then
            echo "VM ${var.vm_name} is ready!"
            exit 0
          fi
        else
          # Show SSH errors in the last 5 attempts for debugging
          echo "Attempt $i/60 - showing SSH errors:"
          if eval ssh $SSH_OPTS $PROXY_CMD '${var.cloud_init_user}'@'${local.vm_ip}' 'echo ready' 2>&1; then
            echo "VM ${var.vm_name} is ready!"
            exit 0
          fi
        fi
        echo "Attempt $i/60 - VM not ready yet, waiting..."
        sleep 10
      done
      echo "Timeout waiting for VM ${var.vm_name}"
      echo "SSH command: ssh $SSH_OPTS $PROXY_CMD '${var.cloud_init_user}'@'${local.vm_ip}' 'echo ready'"
      exit 1
    EOT
  }
}

locals {
  # Get VM IP address
  vm_ip = var.ip_address == "dhcp" ? proxmox_virtual_environment_vm.vm.ipv4_addresses[1][0] : split("/", var.ip_address)[0]
}
