variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "location" {
  type = string
}

variable "location_short" {
  description = "Short region code used in names, e.g. sea for southeastasia."
  type        = string
}

variable "name_suffix" {
  description = "Makes the globally unique names (ACR, Key Vault, Grafana) unique. 3-6 lowercase letters/digits."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]{3,6}$", var.name_suffix))
    error_message = "name_suffix must be 3-6 lowercase letters or digits."
  }
}

variable "admin_member_object_ids" {
  description = "Entra object IDs of the people (or PIM groups) in the cluster-admins group."
  type        = list(string)
  default     = []
}

variable "group_owner_object_ids" {
  description = "Extra owners for the Entra groups besides the identity running Terraform."
  type        = list(string)
  default     = []
}

variable "app" {
  type = object({
    namespace       = string
    service_account = string
  })
  default = {
    namespace       = "slo"
    service_account = "slo-service"
  }
}

variable "network" {
  type = object({
    address_space                  = string
    node_subnet_prefix             = string
    private_endpoint_subnet_prefix = string
  })
}

variable "aks" {
  type = object({
    kubernetes_version      = optional(string)
    sku_tier                = string
    zones                   = list(string)
    outbound_type           = string
    private_cluster_enabled = bool
    authorized_ip_ranges    = optional(list(string), [])
    host_encryption_enabled = optional(bool, true)
    defender_enabled        = optional(bool, false)
    system_pool = object({
      vm_size         = string
      min_count       = number
      max_count       = number
      os_disk_size_gb = number
    })
    user_pool = object({
      vm_size         = string
      min_count       = number
      max_count       = number
      os_disk_size_gb = number
    })
  })
}

variable "registry" {
  type = object({
    sku              = string
    private_endpoint = bool
  })
}

variable "keyvault" {
  type = object({
    soft_delete_retention_days = number
    operator_ip_ranges         = optional(list(string), [])
  })
}

variable "observability" {
  type = object({
    zone_redundant     = bool
    log_retention_days = number
    log_daily_quota_gb = number
    alert_emails       = optional(map(string), {})
  })
}

variable "policy_effect" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
