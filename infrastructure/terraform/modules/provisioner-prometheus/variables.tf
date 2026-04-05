variable "vm_ip" {
  description = "IP address of the monitoring VM"
  type        = string
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key for connecting to VM"
  type        = string
}

variable "bastion_host" {
  description = "SSH bastion/jump host"
  type        = string
  default     = ""
}

variable "bastion_user" {
  description = "SSH bastion user"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for bastion host"
  type        = string
  default     = ""
}

variable "prometheus_retention" {
  type    = string
  default = "30d"
}

variable "grafana_admin_user" {
  type    = string
  default = "admin"
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "orchestrator_host" {
  description = "Orchestrator host:port for metrics scraping"
  type        = string
  default     = ""
}

variable "domain" {
  type    = string
  default = ""
}

variable "dashboard_json_path" {
  description = "Path to dashboard JSON file on the local machine"
  type        = string
  default     = ""
}

variable "depends_on_resource" {
  description = "Resource to depend on (VM creation)"
  type        = any
  default     = null
}
