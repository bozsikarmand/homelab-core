output "vm_id" {
  description = "Proxmox VM ID"
  value       = proxmox_virtual_environment_vm.vm.vm_id
}

output "vm_name" {
  description = "VM name"
  value       = proxmox_virtual_environment_vm.vm.name
}

output "vm_node" {
  description = "Proxmox node where VM is running"
  value       = proxmox_virtual_environment_vm.vm.node_name
}

output "ip_address" {
  description = "VM IP address"
  value       = local.vm_ip
}

output "ipv4_addresses" {
  description = "All IPv4 addresses assigned to the VM"
  value       = proxmox_virtual_environment_vm.vm.ipv4_addresses
}

output "mac_address" {
  description = "MAC address of the primary network interface"
  value       = proxmox_virtual_environment_vm.vm.network_device[0].mac_address
}

output "ssh_user" {
  description = "SSH username for connecting to VM"
  value       = var.cloud_init_user
}

output "ssh_connection" {
  description = "SSH connection string"
  value       = "${var.cloud_init_user}@${local.vm_ip}"
}

output "os_info" {
  description = "Operating system information"
  value = {
    type    = var.os_type
    version = var.os_version
  }
}

output "hardware_info" {
  description = "Hardware configuration"
  value = {
    cpu_cores   = var.cpu_cores
    cpu_sockets = var.cpu_sockets
    memory_mb   = var.memory_mb
    disk_size   = var.disk_size
  }
}

output "fde_enabled" {
  description = "Whether per-VM full-disk encryption is provisioned (ADR-005)"
  value       = var.fde_enabled
}

output "fde_disk_guest_device" {
  description = "Guest device of the FDE boot disk (provisioner-fde converts this to LUKS root)"
  value       = var.fde_enabled ? "${lookup(local.disk_prefix, var.disk_type, "vd")}b" : null
}

output "original_boot_guest_device" {
  description = "Guest device of the original cloud-image boot disk (kept as rollback until the wipe gate)"
  value       = var.fde_enabled ? "${lookup(local.disk_prefix, var.disk_type, "vd")}a" : null
}
