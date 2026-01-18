output "headscale_version" {
  description = "Installed Headscale version"
  value       = var.headscale_version
}

output "server_url" {
  description = "Headscale server URL"
  value       = var.server_url
}

output "base_domain" {
  description = "MagicDNS base domain"
  value       = var.base_domain
}

output "ui_enabled" {
  description = "Whether UI is enabled"
  value       = var.ui_enabled
}

output "initial_users" {
  description = "Created users"
  value       = var.initial_users
}
