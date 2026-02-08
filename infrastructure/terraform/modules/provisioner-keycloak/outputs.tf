output "domain" {
  description = "Keycloak domain"
  value       = var.domain
}

output "admin_user" {
  description = "Keycloak admin username"
  value       = var.admin_user
}

output "admin_password" {
  description = "Keycloak admin password"
  value       = local.admin_password
  sensitive   = true
}

output "db_password" {
  description = "PostgreSQL password"
  value       = local.db_password
  sensitive   = true
}

output "issuer_url" {
  description = "OIDC issuer URL"
  value       = var.realm_name != "" ? "https://${var.domain}/realms/${var.realm_name}" : "https://${var.domain}"
}
