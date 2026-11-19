mock_provider "azurerm" {}

variables {
  name                = "acrslotest01"
  location            = "southeastasia"
  resource_group_name = "rg-test"
  pull_principal_ids  = { kubelet = "33333333-3333-3333-3333-333333333333" }
}

run "no_shared_credentials" {
  command = plan

  assert {
    condition     = azurerm_container_registry.this.admin_enabled == false
    error_message = "ACR admin user must be disabled: it is one shared username/password for the whole registry."
  }
  assert {
    condition     = azurerm_container_registry.this.anonymous_pull_enabled == false
    error_message = "Anonymous pull must be disabled."
  }
}

run "kubelet_gets_pull_only" {
  command = plan

  assert {
    condition     = azurerm_role_assignment.acr_pull["kubelet"].role_definition_name == "AcrPull"
    error_message = "The kubelet identity gets AcrPull and nothing more (no AcrPush, no Contributor)."
  }
  assert {
    condition     = azurerm_role_assignment.acr_pull["kubelet"].principal_id == "33333333-3333-3333-3333-333333333333"
    error_message = "AcrPull must go to the kubelet identity passed in."
  }
  assert {
    condition     = length(azurerm_role_assignment.acr_pull) == 1
    error_message = "Exactly one pull assignment."
  }
}

run "standard_stays_public_without_endpoint" {
  command = plan

  assert {
    condition     = azurerm_container_registry.this.public_network_access_enabled == true && length(azurerm_private_endpoint.acr) == 0
    error_message = "Without a private endpoint the registry must stay reachable (Entra auth still required)."
  }
}

run "premium_private" {
  command = plan

  variables {
    sku = "Premium"
    private_endpoint = {
      enabled             = true
      subnet_id           = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet/subnets/pe"
      private_dns_zone_id = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.azurecr.io"
    }
  }

  assert {
    condition     = azurerm_container_registry.this.public_network_access_enabled == false
    error_message = "With a private endpoint, public access must be off."
  }
  assert {
    condition     = azurerm_container_registry.this.export_policy_enabled == false
    error_message = "A private registry must not allow image export."
  }
  assert {
    condition     = azurerm_private_endpoint.acr[0].private_service_connection[0].subresource_names == tolist(["registry"])
    error_message = "Private endpoint must target the registry sub-resource."
  }
}

run "rejects_private_endpoint_on_standard" {
  command = plan
  variables {
    sku = "Standard"
    private_endpoint = {
      enabled             = true
      subnet_id           = "x"
      private_dns_zone_id = "y"
    }
  }
  expect_failures = [var.private_endpoint]
}
