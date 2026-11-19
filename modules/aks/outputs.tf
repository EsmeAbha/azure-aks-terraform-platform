output "id" {
  value = azurerm_kubernetes_cluster.this.id
}

output "name" {
  value = azurerm_kubernetes_cluster.this.name
}

output "oidc_issuer_url" {
  description = "Issuer that Entra ID trusts for federated (workload identity) credentials."
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "kubelet_object_id" {
  description = "Object ID of the kubelet identity, which is what pulls images from ACR."
  value       = azurerm_user_assigned_identity.kubelet.principal_id
}

# Planned values of the security-relevant settings, so env-level tests (and anyone reading
# `terraform plan`) can check the posture without digging through the cluster resource.
output "posture" {
  value = {
    local_account_disabled    = azurerm_kubernetes_cluster.this.local_account_disabled
    azure_rbac_enabled        = azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled
    workload_identity_enabled = azurerm_kubernetes_cluster.this.workload_identity_enabled
    oidc_issuer_enabled       = azurerm_kubernetes_cluster.this.oidc_issuer_enabled
    private_cluster_enabled   = azurerm_kubernetes_cluster.this.private_cluster_enabled
    authorized_ip_ranges      = try(tolist(azurerm_kubernetes_cluster.this.api_server_access_profile[0].authorized_ip_ranges), [])
    network_plugin            = azurerm_kubernetes_cluster.this.network_profile[0].network_plugin
    network_plugin_mode       = azurerm_kubernetes_cluster.this.network_profile[0].network_plugin_mode
    sku_tier                  = azurerm_kubernetes_cluster.this.sku_tier
    system_pool_zones         = tolist(azurerm_kubernetes_cluster.this.default_node_pool[0].zones)
    user_pool_zones           = tolist(azurerm_kubernetes_cluster_node_pool.user.zones)
    node_public_ip_enabled    = azurerm_kubernetes_cluster.this.default_node_pool[0].node_public_ip_enabled || azurerm_kubernetes_cluster_node_pool.user.node_public_ip_enabled
    azure_policy_enabled      = azurerm_kubernetes_cluster.this.azure_policy_enabled
  }
}
