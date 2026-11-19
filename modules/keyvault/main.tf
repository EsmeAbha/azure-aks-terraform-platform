variable "name" {
  description = "Globally unique, 3-24 characters."
  type        = string
  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", var.name))
    error_message = "Key Vault names are 3-24 letters, digits and hyphens, starting with a letter."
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

variable "soft_delete_retention_days" {
  type    = number
  default = 90
}

variable "private_endpoint_subnet_id" {
  type = string
}

variable "private_dns_zone_id" {
  type = string
}

variable "operator_ip_ranges" {
  description = "Public IPs allowed to reach the vault's data plane to set secret values (dev). Empty = private endpoint only."
  type        = list(string)
  default     = []
}

variable "secret_officer_group_ids" {
  description = "Entra groups that can set and rotate secret values. Static keys so for_each works before apply."
  type        = map(string)
  default     = {}
}

variable "workload" {
  description = "The Kubernetes service account that may read this vault's secrets via workload identity."
  type = object({
    name            = string # identity name suffix, e.g. "slo-service"
    namespace       = string
    service_account = string
    oidc_issuer_url = string
  })
}

variable "tags" {
  type    = map(string)
  default = {}
}

# One vault per application per environment (Microsoft's guidance), so a vault-scoped role
# assignment gives the app exactly its own secrets and nothing else.
# No prevent_destroy, deliberately: soft delete + purge protection already make a destroyed vault
# recoverable for 7 (dev) / 90 (prod) days, and prevent_destroy can't vary per environment, so it
# would block routine dev teardown.
# tflint-ignore: azurerm_resources_missing_prevent_destroy
resource "azurerm_key_vault" "this" {
  #checkov:skip=CKV_AZURE_189:public access is off in prod (asserted by prod test); dev allows only operator_ip_ranges, default Deny
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  tenant_id           = var.tenant_id
  sku_name            = "standard"
  tags                = var.tags

  # Azure RBAC on the data plane instead of access policies: assignments are auditable in one
  # place, can be scoped and are managed by the same PIM/approval flow as other Azure roles.
  rbac_authorization_enabled = true

  # A deleted vault (or secret) can be recovered for the retention period, and nobody, including
  # an Owner with a compromised token, can purge it early.
  purge_protection_enabled   = true
  soft_delete_retention_days = var.soft_delete_retention_days

  public_network_access_enabled = length(var.operator_ip_ranges) > 0
  network_acls {
    default_action = "Deny"
    bypass         = "None"
    ip_rules       = var.operator_ip_ranges
  }
}

resource "azurerm_private_endpoint" "vault" {
  name                = "pe-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  subnet_id           = var.private_endpoint_subnet_id
  tags                = var.tags

  private_service_connection {
    name                           = "psc-${var.name}"
    private_connection_resource_id = azurerm_key_vault.this.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "keyvault"
    private_dns_zone_ids = [var.private_dns_zone_id]
  }
}

# --- Workload identity for the app --------------------------------------------------------------
# The pod presents its projected service-account token (issued by the cluster's OIDC issuer);
# Entra ID swaps it for an access token for this identity, but only if issuer, subject and
# audience match exactly. A pod in another namespace or with another service account gets nothing.

resource "azurerm_user_assigned_identity" "workload" {
  name                = "id-${var.workload.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "workload" {
  name                      = "fic-${var.workload.namespace}-${var.workload.service_account}"
  user_assigned_identity_id = azurerm_user_assigned_identity.workload.id
  issuer                    = var.workload.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.workload.namespace}:${var.workload.service_account}"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "workload_secrets_user" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets User" # read secret values; cannot list keys, write or delete
  principal_id         = azurerm_user_assigned_identity.workload.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "secret_officers" {
  for_each             = var.secret_officer_group_ids
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = each.value
  principal_type       = "Group"
}

output "id" {
  value = azurerm_key_vault.this.id
}

output "name" {
  value = azurerm_key_vault.this.name
}

output "workload_client_id" {
  description = "Goes into the service account annotation azure.workload.identity/client-id."
  value       = azurerm_user_assigned_identity.workload.client_id
}

output "posture" {
  value = {
    rbac_authorization_enabled    = azurerm_key_vault.this.rbac_authorization_enabled
    purge_protection_enabled      = azurerm_key_vault.this.purge_protection_enabled
    public_network_access_enabled = azurerm_key_vault.this.public_network_access_enabled
    network_default_action        = azurerm_key_vault.this.network_acls[0].default_action
    federated_subject             = azurerm_federated_identity_credential.workload.subject
    federated_issuer              = azurerm_federated_identity_credential.workload.issuer
  }
}
