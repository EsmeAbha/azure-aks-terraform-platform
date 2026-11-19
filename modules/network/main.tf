locals {
  # Private Link zones for the PaaS services the cluster talks to. The AKS zone is only needed
  # when the API server is private; it is region-specific.
  private_dns_zones = merge(
    {
      acr      = "privatelink.azurecr.io"
      keyvault = "privatelink.vaultcore.azure.net"
    },
    var.private_cluster_enabled ? { aks = "privatelink.${lower(replace(var.location, " ", ""))}.azmk8s.io" } : {}
  )
}

resource "azurerm_virtual_network" "this" {
  name                = "vnet-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = [var.address_space]
  tags                = var.tags
}

resource "azurerm_subnet" "nodes" {
  name                 = "snet-aks-nodes"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.node_subnet_prefix]

  # No implicit internet egress for VMs: egress goes through the cluster's outbound type
  # (load balancer or NAT gateway), which is explicit and auditable.
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "private_endpoints" {
  name                 = "snet-private-endpoints"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.private_endpoint_subnet_prefix]

  default_outbound_access_enabled = false
  # Make the subnet NSG apply to private endpoints (it is ignored by default).
  private_endpoint_network_policies = "Enabled"
}

# --- NSGs -------------------------------------------------------------------------------------
# Azure's default rules already allow VNet<->VNet and AzureLoadBalancer inbound and deny the rest.
# The explicit rules below make the intent reviewable and keep working if someone adds a broad
# allow at a higher priority number by mistake.

resource "azurerm_network_security_group" "nodes" {
  name                = "nsg-${var.name_prefix}-nodes"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  security_rule {
    name                       = "deny-internet-inbound"
    description                = "Nodes have no public IPs and the service is not exposed publicly from this subnet."
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "private_endpoints" {
  name                = "nsg-${var.name_prefix}-pe"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  security_rule {
    name                       = "allow-nodes-https"
    description                = "Only cluster nodes may reach ACR and Key Vault private endpoints."
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.node_subnet_prefix
    destination_address_prefix = var.private_endpoint_subnet_prefix
  }

  security_rule {
    name                       = "deny-all-other-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "nodes" {
  subnet_id                 = azurerm_subnet.nodes.id
  network_security_group_id = azurerm_network_security_group.nodes.id
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.private_endpoints.id
}

# --- Private DNS --------------------------------------------------------------------------------

resource "azurerm_private_dns_zone" "this" {
  for_each            = local.private_dns_zones
  name                = each.value
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each             = local.private_dns_zones
  name                 = "link-${var.name_prefix}-${each.key}"
  private_dns_zone_id  = azurerm_private_dns_zone.this[each.key].id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}
