output "api_addr" {
  description = "OpenBao API address"
  value       = var.api_addr
}

output "init_output_path" {
  description = "Path to initialization output file on the VM"
  value       = "~/.openbao/init-output.json"
}

output "approle_credentials_path" {
  description = "Path to AppRole credentials file on the VM"
  value       = "~/.openbao/approle-credentials.json"
}
