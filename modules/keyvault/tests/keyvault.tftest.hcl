mock_provider "azurerm" {}

variables {
  name                       = "kv-slo-test-01"
  location                   = "southeastasia"
  resource_group_name        = "rg-test"
  tenant_id                  = "00000000-0000-0000-0000-000000000001"
  private_endpoint_subnet_id = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet/subnets/pe"
  private_dns_zone_id        = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.vaultcore.azure.net"
  secret_officer_group_ids   = { admins = "11111111-1111-1111-1111-111111111111" }
  workload = {
    name            = "slo-service-test"
    namespace       = "slo"
    service_account = "slo-service"
    oidc_issuer_url = "https://southeastasia.oic.prod-aks.azure.com/tenant/cluster/"
  }
}

run "vault_hardening" {
  command = plan

  assert {
    condition     = azurerm_key_vault.this.rbac_authorization_enabled == true
    error_message = "Key Vault must use Azure RBAC, not access policies."
  }
  assert {
    condition     = azurerm_key_vault.this.purge_protection_enabled == true
    error_message = "Purge protection must be on, so deleted secrets can't be destroyed before the retention period."
  }
  assert {
    condition     = azurerm_key_vault.this.network_acls[0].default_action == "Deny" && azurerm_key_vault.this.network_acls[0].bypass == "None"
    error_message = "Vault firewall must default to Deny with no trusted-service bypass."
  }
  assert {
    condition     = azurerm_key_vault.this.public_network_access_enabled == false
    error_message = "With no operator IPs the vault must be private-endpoint only."
  }
  assert {
    condition     = azurerm_private_endpoint.vault.private_service_connection[0].subresource_names == tolist(["vault"])
    error_message = "Private endpoint must target the vault sub-resource."
  }
}

run "federation_is_pinned_to_one_service_account" {
  command = plan

  assert {
    condition     = azurerm_federated_identity_credential.workload.subject == "system:serviceaccount:slo:slo-service"
    error_message = "Federated credential must trust exactly one namespace/service account."
  }
  assert {
    condition     = azurerm_federated_identity_credential.workload.issuer == "https://southeastasia.oic.prod-aks.azure.com/tenant/cluster/"
    error_message = "Federated credential must trust this cluster's OIDC issuer only."
  }
  assert {
    condition     = azurerm_federated_identity_credential.workload.audience == tolist(["api://AzureADTokenExchange"])
    error_message = "Audience must be the Entra token-exchange audience."
  }
}

run "app_can_only_read_secrets" {
  command = plan

  assert {
    condition     = azurerm_role_assignment.workload_secrets_user.role_definition_name == "Key Vault Secrets User"
    error_message = "The app identity gets read-only access to secret values."
  }
  assert {
    condition     = azurerm_role_assignment.secret_officers["admins"].principal_type == "Group"
    error_message = "Write access to secrets goes to a group, not individuals."
  }
}

run "dev_operator_ip_opens_firewall_only_for_that_ip" {
  command = plan
  variables {
    operator_ip_ranges = ["203.0.113.10/32"]
  }

  assert {
    condition     = azurerm_key_vault.this.public_network_access_enabled == true && azurerm_key_vault.this.network_acls[0].ip_rules == toset(["203.0.113.10/32"])
    error_message = "Operator IPs open the public endpoint for those IPs only."
  }
  assert {
    condition     = azurerm_key_vault.this.network_acls[0].default_action == "Deny"
    error_message = "Everything else stays denied."
  }
}
