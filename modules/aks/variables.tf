variable "name" {
  type = string
}

variable "environment" {
  description = "dev or prod. prod turns on the stricter validations below."
  type        = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "tenant_id" {
  type = string
}

variable "kubernetes_version" {
  description = "Minor version alias such as \"1.34\"; null means the AKS default at create time. Patches arrive via automatic_upgrade_channel."
  type        = string
  default     = null
}

variable "sku_tier" {
  description = "Free (no SLA) or Standard (financially backed API server SLA)."
  type        = string
  default     = "Free"
  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.sku_tier)
    error_message = "sku_tier must be Free, Standard or Premium."
  }
}

variable "zones" {
  description = "Availability zones for both node pools."
  type        = list(string)
  default     = []
  validation {
    condition     = var.environment != "prod" || length(var.zones) >= 2
    error_message = "prod node pools must span at least 2 availability zones."
  }
}

variable "node_subnet_id" {
  type = string
}

variable "vnet_id" {
  description = "The control-plane identity gets Network Contributor here to manage internal load balancers."
  type        = string
}

variable "pod_cidr" {
  description = "Overlay pod CIDR. Not routable outside the cluster; must not overlap the VNet."
  type        = string
  default     = "192.168.0.0/16"
}

variable "service_cidr" {
  type    = string
  default = "172.16.0.0/16"
}

variable "dns_service_ip" {
  type    = string
  default = "172.16.0.10"
}

variable "outbound_type" {
  description = "loadBalancer (cheapest) or managedNATGateway (more SNAT ports, one stable egress IP)."
  type        = string
  default     = "loadBalancer"
  validation {
    condition     = contains(["loadBalancer", "managedNATGateway"], var.outbound_type)
    error_message = "outbound_type must be loadBalancer or managedNATGateway."
  }
}

variable "private_cluster_enabled" {
  description = "Private API server (no public endpoint). kubectl then needs a runner or VPN inside the VNet."
  type        = bool
  default     = false
}

variable "private_dns_zone_id" {
  description = "Custom privatelink.<region>.azmk8s.io zone ID, used when private_cluster_enabled."
  type        = string
  default     = null
}

variable "authorized_ip_ranges" {
  description = "CIDRs allowed to reach a public API server. Required when the cluster is not private."
  type        = list(string)
  default     = []

  validation {
    condition     = var.private_cluster_enabled || length(var.authorized_ip_ranges) > 0
    error_message = "A public API server must be restricted with authorized_ip_ranges."
  }
  validation {
    condition     = alltrue([for c in var.authorized_ip_ranges : !contains(["0.0.0.0/0", "0.0.0.0/1", "128.0.0.0/1", "*"], c)])
    error_message = "authorized_ip_ranges must not open the API server to the whole internet."
  }
}

variable "admin_group_object_ids" {
  description = "Entra ID groups that get cluster-admin. With local accounts disabled this is the only way in."
  type        = list(string)
  validation {
    condition     = length(var.admin_group_object_ids) > 0
    error_message = "At least one Entra ID admin group is required, or nobody can administer the cluster."
  }
}

variable "namespace_reader_groups" {
  description = "Map of Kubernetes namespace => Entra group object ID that gets read-only access to that namespace only."
  type        = map(string)
  default     = {}
}

variable "system_pool" {
  type = object({
    vm_size         = string
    min_count       = number
    max_count       = number
    os_disk_size_gb = number
  })
}

variable "user_pool" {
  type = object({
    vm_size         = string
    min_count       = number
    max_count       = number
    os_disk_size_gb = number
  })
}

variable "host_encryption_enabled" {
  description = "Encrypt temp and cache disks at the VM host. Needs the EncryptionAtHost feature registered on the subscription."
  type        = bool
  default     = true
}

variable "log_analytics_workspace_id" {
  type = string
}

variable "defender_enabled" {
  description = "Microsoft Defender for Containers sensor (billed per vCore)."
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
