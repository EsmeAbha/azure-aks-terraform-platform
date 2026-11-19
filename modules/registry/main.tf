variable "name" {
  description = "Globally unique, 5-50 lowercase alphanumerics."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]{5,50}$", var.name))
    error_message = "ACR names are 5-50 lowercase letters and digits."
  }
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "sku" {
  type    = string
  default = "Standard"
  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.sku)
    error_message = "sku must be Basic, Standard or Premium."
  }
}

variable "private_endpoint" {
  description = "Reach the registry only through a private endpoint (Premium only). Disables public access."
  type = object({
    enabled             = bool
    subnet_id           = optional(string)
    private_dns_zone_id = optional(string)
  })
  default = { enabled = false }

  validation {
    condition     = !var.private_endpoint.enabled || (var.private_endpoint.subnet_id != null && var.private_endpoint.private_dns_zone_id != null)
    error_message = "A private endpoint needs subnet_id and private_dns_zone_id."
  }
  validation {
    condition     = !var.private_endpoint.enabled || var.sku == "Premium"
    error_message = "Private endpoints on ACR need the Premium SKU."
  }
}

variable "pull_principal_ids" {
  description = "Principals (the AKS kubelet identity) that get AcrPull. Map key is a static label so for_each works before apply."
  type        = map(string)
}

variable "tags" {
  type    = map(string)
  default = {}
}

locals {
  premium = var.sku == "Premium"
}

resource "azurerm_container_registry" "this" {
  #checkov:skip=CKV_AZURE_139:public access is off in prod (private endpoint, asserted by prod test); dev Standard SKU can't use private endpoints
  #checkov:skip=CKV_AZURE_233:zone redundancy is on for Premium (prod); not available on Standard (dev)
  #checkov:skip=CKV_AZURE_165:single-region platform; geo-replication would need a second region and Premium in both
  #checkov:skip=CKV_AZURE_164:trust_policy (Docker Content Trust) was removed in azurerm v5; signing belongs to cosign/Notation + admission policy
  #checkov:skip=CKV_AZURE_166:quarantine needs an external scanner integration; scanning is CI (Trivy) and Defender for Containers, not set up here
  #checkov:skip=CKV_AZURE_163:image scanning is Defender for Containers (a subscription-level plan), outside this repo
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = var.sku
  tags                = var.tags

  # No shared username/password and no anonymous pulls: every pull and push is an Entra identity
  # with a role, so access is per-identity, logged and revocable.
  admin_enabled          = false
  anonymous_pull_enabled = false

  public_network_access_enabled = !var.private_endpoint.enabled

  # Premium-only hardening. Ignored (null) on Standard so the plan stays valid for dev.
  zone_redundancy_enabled  = local.premium ? true : null
  data_endpoint_enabled    = local.premium ? true : null
  retention_policy_in_days = local.premium ? 7 : null # untagged manifests are deleted after 7 days
  # Images can't be exported out of a private registry (needs public access off).
  export_policy_enabled = var.private_endpoint.enabled ? false : null
}

resource "azurerm_role_assignment" "acr_pull" {
  for_each                         = var.pull_principal_ids
  scope                            = azurerm_container_registry.this.id
  role_definition_name             = "AcrPull"
  principal_id                     = each.value
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true # kubelet identity is brand new; avoid replication-lag failures
}

resource "azurerm_private_endpoint" "acr" {
  count               = var.private_endpoint.enabled ? 1 : 0
  name                = "pe-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  subnet_id           = var.private_endpoint.subnet_id
  tags                = var.tags

  private_service_connection {
    name                           = "psc-${var.name}"
    private_connection_resource_id = azurerm_container_registry.this.id
    subresource_names              = ["registry"]
    is_manual_connection           = false
  }

  # The zone group writes both <name>.azurecr.io and the regional data endpoint records.
  private_dns_zone_group {
    name                 = "acr"
    private_dns_zone_ids = [var.private_endpoint.private_dns_zone_id]
  }
}

output "id" {
  value = azurerm_container_registry.this.id
}

output "login_server" {
  value = azurerm_container_registry.this.login_server
}

output "posture" {
  value = {
    admin_enabled                 = azurerm_container_registry.this.admin_enabled
    anonymous_pull_enabled        = azurerm_container_registry.this.anonymous_pull_enabled
    public_network_access_enabled = azurerm_container_registry.this.public_network_access_enabled
    sku                           = azurerm_container_registry.this.sku
    pull_role_principals          = { for k, r in azurerm_role_assignment.acr_pull : k => { role = r.role_definition_name, principal_id = r.principal_id } }
  }
}
