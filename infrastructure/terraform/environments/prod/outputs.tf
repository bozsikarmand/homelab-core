# =============================================================================
# Proxy VM Outputs
# =============================================================================

output "proxy_vm_id" {
  description = "Proxy VM ID"
  value       = module.proxy_vm.vm_id
}

output "proxy_vm_ip" {
  description = "Proxy VM IP address"
  value       = module.proxy_vm.ip_address
}

output "proxy_ssh_connection" {
  description = "SSH connection string for proxy"
  value       = module.proxy_vm.ssh_connection
}

output "traefik_version" {
  description = "Installed Traefik version"
  value       = module.provisioner_proxy.traefik_version
}

# =============================================================================
# Headscale VM Outputs
# =============================================================================

output "headscale_vm_id" {
  description = "Headscale VM ID"
  value       = module.headscale_vm.vm_id
}

output "headscale_vm_ip" {
  description = "Headscale VM IP address"
  value       = module.headscale_vm.ip_address
}

output "headscale_ssh_connection" {
  description = "SSH connection string for Headscale"
  value       = module.headscale_vm.ssh_connection
}

output "headscale_server_url" {
  description = "Headscale server URL"
  value       = module.provisioner_headscale.server_url
}

output "headscale_base_domain" {
  description = "Headscale MagicDNS base domain"
  value       = module.provisioner_headscale.base_domain
}

# =============================================================================
# Summary
# =============================================================================

output "summary" {
  description = "Homelab Core infrastructure summary"
  value       = <<-EOT
    ============================================================
    HOMELAB CORE INFRASTRUCTURE
    ============================================================

    PROXY VM (Traefik + Cloudflare Tunnel)
      VM ID:    ${module.proxy_vm.vm_id}
      IP:       ${module.proxy_vm.ip_address}
      SSH:      ssh ${module.proxy_vm.ssh_connection}
      Traefik:  v${module.provisioner_proxy.traefik_version}

    HEADSCALE VM (Self-hosted Tailscale)
      VM ID:    ${module.headscale_vm.vm_id}
      IP:       ${module.headscale_vm.ip_address}
      SSH:      ssh ${module.headscale_vm.ssh_connection}
      URL:      ${module.provisioner_headscale.server_url}
      Domain:   ${module.provisioner_headscale.base_domain}

    ============================================================
  EOT
}
