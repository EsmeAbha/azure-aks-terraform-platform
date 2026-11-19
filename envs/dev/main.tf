terraform {
  required_version = ">= 1.9"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.14"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.10"
    }
  }

  # Remote state in an Azure Storage blob container (state is locked with a blob lease).
  # The storage account is NOT created by this repo: it must exist before `terraform init`.
  # See backend.hcl.example and the README ("Apply it"). Init with:
  #   terraform init -backend-config=backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  subscription_id = var.subscription_id
  # v5 registers no resource providers by default; register only what this stack uses.
  resource_providers_to_register = [
    "Microsoft.ContainerService",
    "Microsoft.ContainerRegistry",
    "Microsoft.KeyVault",
    "Microsoft.Network",
    "Microsoft.ManagedIdentity",
    "Microsoft.OperationalInsights",
    "Microsoft.Insights",
    "Microsoft.Monitor",
    "Microsoft.Dashboard",
    "Microsoft.AlertsManagement",
    "Microsoft.PolicyInsights",
  ]
  storage_use_azuread = true

  features {
    key_vault {
      # Never purge on destroy: purge protection would refuse anyway, and soft-deleted secrets
      # are the recovery path after an accidental destroy.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

provider "azuread" {}

variable "subscription_id" {
  description = "Target subscription. Set via TF_VAR_subscription_id or ARM_SUBSCRIPTION_ID."
  type        = string
}

variable "admin_member_object_ids" {
  type    = list(string)
  default = []
}

variable "operator_ip_ranges" {
  description = "Your public egress IP(s) for kubectl and for setting Key Vault secrets in dev."
  type        = list(string)
  # 203.0.113.0/24 is the RFC 5737 documentation range: replace it with your own /32.
  default = ["203.0.113.10/32"]

  validation {
    condition     = length(var.operator_ip_ranges) > 0 && alltrue([for c in var.operator_ip_ranges : can(cidrhost(c, 0)) && tonumber(split("/", c)[1]) >= 24])
    error_message = "operator_ip_ranges must be specific CIDRs (/24 or narrower), never 0.0.0.0/0."
  }
}

module "platform" {
  source         = "../../modules/platform"
  environment    = "dev"
  location       = "southeastasia"
  location_short = "sea"
  name_suffix    = "esm1"
  policy_effect  = "Audit" # report violations in dev, don't block experiments

  admin_member_object_ids = var.admin_member_object_ids

  network = {
    address_space                  = "10.40.0.0/16"
    node_subnet_prefix             = "10.40.0.0/22"
    private_endpoint_subnet_prefix = "10.40.8.0/24"
  }

  aks = {
    sku_tier                = "Free"
    zones                   = []
    outbound_type           = "loadBalancer"
    private_cluster_enabled = false
    authorized_ip_ranges    = var.operator_ip_ranges
    system_pool = {
      vm_size         = "Standard_D2ds_v5"
      min_count       = 1
      max_count       = 2
      os_disk_size_gb = 64 # ephemeral OS disk must fit the 75 GiB local temp disk
    }
    user_pool = {
      vm_size         = "Standard_D2ds_v5"
      min_count       = 1
      max_count       = 3
      os_disk_size_gb = 64
    }
  }

  registry = {
    sku              = "Standard"
    private_endpoint = false # needs Premium; dev pulls over the public endpoint with Entra auth
  }

  keyvault = {
    soft_delete_retention_days = 7
    operator_ip_ranges         = var.operator_ip_ranges
  }

  observability = {
    zone_redundant     = false
    log_retention_days = 30
    log_daily_quota_gb = 1
  }
}

output "cluster_name" {
  value = module.platform.cluster_name
}

output "resource_group_name" {
  value = module.platform.resource_group_name
}

output "acr_login_server" {
  value = module.platform.acr_login_server
}

output "grafana_endpoint" {
  value = module.platform.grafana_endpoint
}

output "workload_identity" {
  value = module.platform.workload_identity
}

output "prometheus_rules" {
  value = module.platform.prometheus_rules
}

output "posture" {
  value = module.platform.posture
}
