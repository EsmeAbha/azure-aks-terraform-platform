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
  # Use a different state key (and ideally a different storage account) from dev.
  #   terraform init -backend-config=backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  subscription_id = var.subscription_id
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

variable "alert_emails" {
  description = "On-call addresses for severity=page alerts."
  type        = map(string)
  default     = {}
}

module "platform" {
  source         = "../../modules/platform"
  environment    = "prod"
  location       = "southeastasia"
  location_short = "sea"
  name_suffix    = "esm1"
  policy_effect  = "Deny" # non-compliant pods are rejected at admission

  admin_member_object_ids = var.admin_member_object_ids

  network = {
    address_space                  = "10.50.0.0/16"
    node_subnet_prefix             = "10.50.0.0/22"
    private_endpoint_subnet_prefix = "10.50.8.0/24"
  }

  aks = {
    sku_tier                = "Standard" # API server SLA
    zones                   = ["1", "2", "3"]
    outbound_type           = "managedNATGateway"
    private_cluster_enabled = true # no public API endpoint at all
    system_pool = {
      vm_size         = "Standard_D4ds_v5"
      min_count       = 3 # one per zone
      max_count       = 5
      os_disk_size_gb = 128 # fits the 150 GiB local temp disk
    }
    user_pool = {
      vm_size         = "Standard_D4ds_v5"
      min_count       = 3
      max_count       = 9
      os_disk_size_gb = 128
    }
  }

  registry = {
    sku              = "Premium"
    private_endpoint = true
  }

  keyvault = {
    soft_delete_retention_days = 90
    operator_ip_ranges         = [] # private endpoint only; set secrets from inside the VNet
  }

  observability = {
    zone_redundant     = true
    log_retention_days = 90
    log_daily_quota_gb = 5
    alert_emails       = var.alert_emails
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
