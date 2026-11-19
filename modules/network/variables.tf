variable "name_prefix" {
  description = "Prefix for resource names, e.g. \"slo-prod-sea\"."
  type        = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "address_space" {
  description = "VNet address space. Pods do NOT use it: Azure CNI Overlay gives pods addresses from a separate, non-routable pod CIDR."
  type        = string
  default     = "10.40.0.0/16"
}

variable "node_subnet_prefix" {
  description = "Subnet for node NICs and internal load balancers. Overlay means only nodes take VNet IPs, so a /22 holds ~1000 nodes."
  type        = string
  default     = "10.40.0.0/22"
}

variable "private_endpoint_subnet_prefix" {
  type    = string
  default = "10.40.8.0/24"
}

variable "private_cluster_enabled" {
  description = "Create the private DNS zone for a private AKS API server."
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
