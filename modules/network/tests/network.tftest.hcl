mock_provider "azurerm" {}

variables {
  name_prefix         = "slo-test"
  location            = "southeastasia"
  resource_group_name = "rg-test"
}

run "subnets_and_nsgs" {
  command = plan

  assert {
    condition     = azurerm_subnet.nodes.default_outbound_access_enabled == false && azurerm_subnet.private_endpoints.default_outbound_access_enabled == false
    error_message = "No implicit default outbound internet access on any subnet."
  }
  assert {
    condition     = azurerm_subnet.private_endpoints.private_endpoint_network_policies == "Enabled"
    error_message = "NSG must apply to private endpoints."
  }
  assert {
    condition = anytrue([
      for r in azurerm_network_security_group.nodes.security_rule :
      r.direction == "Inbound" && r.access == "Deny" && r.source_address_prefix == "Internet"
    ])
    error_message = "Node subnet must deny inbound from the internet."
  }
  assert {
    condition = alltrue([
      for r in azurerm_network_security_group.private_endpoints.security_rule :
      r.access == "Deny" || (r.source_address_prefix == var.node_subnet_prefix && r.destination_port_range == "443")
    ])
    error_message = "Private endpoints accept only HTTPS from the node subnet."
  }
}

run "public_cluster_has_no_aks_zone" {
  command = plan

  assert {
    condition     = toset(keys(azurerm_private_dns_zone.this)) == toset(["acr", "keyvault"])
    error_message = "Only ACR and Key Vault zones without a private API server."
  }
}

run "private_cluster_gets_regional_aks_zone" {
  command = plan
  variables {
    private_cluster_enabled = true
  }

  assert {
    condition     = azurerm_private_dns_zone.this["aks"].name == "privatelink.southeastasia.azmk8s.io"
    error_message = "Private API server zone must be the regional azmk8s.io Private Link zone."
  }
  assert {
    condition     = length(azurerm_private_dns_zone_virtual_network_link.this) == 3 && alltrue([for l in azurerm_private_dns_zone_virtual_network_link.this : !l.registration_enabled])
    error_message = "Every zone must be linked to the VNet, without auto-registration."
  }
}
