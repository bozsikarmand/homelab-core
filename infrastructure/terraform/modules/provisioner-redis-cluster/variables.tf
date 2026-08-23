variable "ssh_host" {
  description = "SSH host IP address"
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
  description = "Redis cluster node name"
  type        = string
  default     = "redis-1"
}

variable "node_index" {
  description = "Zero-based index of this node"
  type        = number
  default     = 0
}

variable "cluster_nodes" {
  description = "List of Redis cluster node IPs"
  type        = list(string)
  default     = []
}

variable "redis_password" {
  description = "Redis cluster password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "master_port" {
  description = "Redis master port"
  type        = number
  default     = 6379
}

variable "replica_port" {
  description = "Redis replica port"
  type        = number
  default     = 6380
}

variable "cluster_bus_port_offset" {
  description = "Cluster bus port offset from client port"
  type        = number
  default     = 10000
}
