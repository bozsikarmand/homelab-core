variable "ssh_host" {
  description = "SSH host to connect to"
  type        = string
}

variable "ssh_user" {
  description = "SSH username"
  type        = string
  default     = "deploy"
}

variable "ssh_private_key_path" {
  description = "Path to SSH private key"
  type        = string
}

variable "ssh_port" {
  description = "SSH port"
  type        = number
  default     = 22
}

variable "bastion_host" {
  description = "SSH bastion/jump host"
  type        = string
  default     = null
}

variable "bastion_user" {
  description = "SSH user for the bastion"
  type        = string
  default     = "root"
}

variable "bastion_private_key_path" {
  description = "Path to SSH private key for the bastion"
  type        = string
  default     = null
}

variable "node_name" {
  description = "Patroni node name"
  type        = string
  default     = "postgresql-ha-1"
}

variable "node_index" {
  description = "Zero-based index of this node in the cluster"
  type        = number
  default     = 0
}

variable "cluster_nodes" {
  description = "List of Patroni cluster node hostnames/IP addresses"
  type        = list(string)
  default     = []
}

variable "postgres_version" {
  description = "PostgreSQL major version"
  type        = string
  default     = "16"
}

variable "postgres_data_dir" {
  description = "PostgreSQL data directory"
  type        = string
  default     = "/var/lib/pgsql/data"
}

variable "superuser_username" {
  description = "PostgreSQL superuser name"
  type        = string
  default     = "postgres"
}

variable "superuser_password" {
  description = "PostgreSQL superuser password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "repl_username" {
  description = "Replication user name"
  type        = string
  default     = "replicator"
}

variable "repl_password" {
  description = "Replication user password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "admin_username" {
  description = "Application/admin user name created during bootstrap"
  type        = string
  default     = "admin"
}

variable "admin_password" {
  description = "Application/admin user password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "admin_database" {
  description = "Application/admin database created during bootstrap"
  type        = string
  default     = "appdb"
}

variable "listen_address" {
  description = "Address PostgreSQL listens on"
  type        = string
  default     = "0.0.0.0"
}

variable "extra_databases" {
  description = "List of extra databases to create. Each item must have name, owner, and password keys."
  type = list(object({
    name     = string
    owner    = string
    password = string
  }))
  sensitive = true
  default   = []
}
