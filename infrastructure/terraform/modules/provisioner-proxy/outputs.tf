output "traefik_version" {
  description = "Installed Traefik version"
  value       = var.traefik_version
}

output "cloudflare_tunnel_enabled" {
  description = "Whether Cloudflare Tunnel is enabled"
  value       = var.cloudflare_tunnel_enabled
}

output "domain" {
  description = "Configured domain"
  value       = var.domain
}
