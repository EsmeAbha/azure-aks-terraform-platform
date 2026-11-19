# One environment of the platform: wires the modules together. envs/dev and envs/prod are thin
# roots that pick the sizes and the security dials; everything else is identical by construction.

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
}

data "azurerm_client_config" "current" {}
data "azuread_client_config" "current" {}

locals {
  prefix = "slo-${var.environment}-${var.location_short}"
  tags = merge(var.tags, {
    environment = var.environment
    service     = "slo-service"
    managed-by  = "terraform"
    repo        = "aks-platform"
  })
  owners = toset(concat([data.azuread_client_config.current.object_id], var.group_owner_object_ids))
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.prefix}"
  location = var.location
  tags     = local.tags
}

# --- Entra ID groups --------------------------------------------------------------------------------
# Access is granted to groups, never to individual users, so joining/leaving the team is a group
# membership change (reviewable in Entra ID) rather than a Terraform change.

resource "azuread_group" "cluster_admins" {
  display_name     = "aks-${var.environment}-cluster-admins"
  description      = "cluster-admin on aks-${local.prefix} and Grafana Admin. Membership should be PIM-eligible, not permanent."
  security_enabled = true
  owners           = local.owners
  members          = var.admin_member_object_ids
}

resource "azuread_group" "app_readers" {
  display_name     = "aks-${var.environment}-${var.app.namespace}-readers"
  description      = "Read-only kubectl access to namespace ${var.app.namespace} only."
  security_enabled = true
  owners           = local.owners
}

# --- Modules ---------------------------------------------------------------------------------------

module "network" {
  source                         = "../network"
  name_prefix                    = local.prefix
  location                       = var.location
  resource_group_name            = azurerm_resource_group.this.name
  address_space                  = var.network.address_space
  node_subnet_prefix             = var.network.node_subnet_prefix
  private_endpoint_subnet_prefix = var.network.private_endpoint_subnet_prefix
  private_cluster_enabled        = var.aks.private_cluster_enabled
  tags                           = local.tags
}

module "observability" {
  source              = "../observability"
  name_prefix         = local.prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  cluster_id          = module.aks.id
  cluster_name        = module.aks.name
  grafana_name        = substr("graf-${var.environment}-${var.name_suffix}", 0, 23)
  zone_redundant      = var.observability.zone_redundant
  log_retention_days  = var.observability.log_retention_days
  log_daily_quota_gb  = var.observability.log_daily_quota_gb
  alert_emails        = var.observability.alert_emails
  tags                = local.tags

  grafana_admin_group_ids = { cluster_admins = azuread_group.cluster_admins.object_id }
}

module "aks" {
  source                     = "../aks"
  name                       = "aks-${local.prefix}"
  environment                = var.environment
  location                   = var.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  kubernetes_version         = var.aks.kubernetes_version
  sku_tier                   = var.aks.sku_tier
  zones                      = var.aks.zones
  vnet_id                    = module.network.vnet_id
  node_subnet_id             = module.network.node_subnet_id
  outbound_type              = var.aks.outbound_type
  private_cluster_enabled    = var.aks.private_cluster_enabled
  private_dns_zone_id        = lookup(module.network.private_dns_zone_ids, "aks", null)
  authorized_ip_ranges       = var.aks.authorized_ip_ranges
  admin_group_object_ids     = [azuread_group.cluster_admins.object_id]
  namespace_reader_groups    = { (var.app.namespace) = azuread_group.app_readers.object_id }
  system_pool                = var.aks.system_pool
  user_pool                  = var.aks.user_pool
  host_encryption_enabled    = var.aks.host_encryption_enabled
  defender_enabled           = var.aks.defender_enabled
  log_analytics_workspace_id = module.observability.log_analytics_workspace_id
  tags                       = local.tags
}

module "registry" {
  source              = "../registry"
  name                = "acrslo${var.environment}${var.name_suffix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = var.registry.sku
  pull_principal_ids  = { kubelet = module.aks.kubelet_object_id }
  tags                = local.tags

  private_endpoint = {
    enabled             = var.registry.private_endpoint
    subnet_id           = module.network.private_endpoint_subnet_id
    private_dns_zone_id = module.network.private_dns_zone_ids["acr"]
  }
}

module "keyvault" {
  source                     = "../keyvault"
  name                       = "kv-slo-${var.environment}-${var.name_suffix}"
  location                   = var.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  soft_delete_retention_days = var.keyvault.soft_delete_retention_days
  operator_ip_ranges         = var.keyvault.operator_ip_ranges
  private_endpoint_subnet_id = module.network.private_endpoint_subnet_id
  private_dns_zone_id        = module.network.private_dns_zone_ids["keyvault"]
  secret_officer_group_ids   = { cluster_admins = azuread_group.cluster_admins.object_id }
  tags                       = local.tags

  workload = {
    name            = "slo-service-${var.environment}"
    namespace       = var.app.namespace
    service_account = var.app.service_account
    oidc_issuer_url = module.aks.oidc_issuer_url
  }
}

module "policy" {
  source           = "../policy"
  cluster_id       = module.aks.id
  effect           = var.policy_effect
  allowed_registry = module.registry.login_server
}
