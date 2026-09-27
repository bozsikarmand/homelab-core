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

variable "listen_port" {
  description = "WireGuard UDP listen port"
  type        = number
  default     = 51820
}

variable "vpn_subnet" {
  description = "WireGuard VPN subnet"
  type        = string
  default     = "10.200.200.0/24"
}

variable "server_ip" {
  description = "Server IP inside the VPN subnet"
  type        = string
  default     = "10.200.200.1"
}

variable "peers" {
  description = "List of peer configurations {name, allowed_ips}"
  type = list(object({
    name        = string
    allowed_ips = string
  }))
  default = []
}

variable "wstunnel_prefix" {
  description = "HTTP upgrade path prefix restricting the wstunnel server (empty = wstunnel not installed)"
  type        = string
  default     = ""
}
