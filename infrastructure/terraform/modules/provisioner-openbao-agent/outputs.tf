output "agent_installed" {
  description = "Whether the OpenBao Agent was successfully installed"
  value       = true
  depends_on  = [null_resource.templates_and_start]
}
