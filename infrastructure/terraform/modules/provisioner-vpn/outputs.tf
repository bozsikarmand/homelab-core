output "vpn_host" {
  description = "Public VPN endpoint hostname"
  value       = var.wstunnel_domain != "" ? var.wstunnel_domain : "vpn.${var.domain}"
}
