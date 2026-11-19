# Plan-time checks of the AKS module against a mocked azurerm provider: no Azure account, no
# credentials, no network. They assert what Terraform would send to Azure, not what Azure does.

mock_provider "azurerm" {
  # Used only by the one `command = apply` run: the provider validates IDs and UUIDs, so the
  # mocked computed values have to look like real ones.
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-test"
      principal_id = "66666666-6666-6666-6666-666666666666"
      client_id    = "77777777-7777-7777-7777-777777777777"
    }
  }
  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ContainerService/managedClusters/aks-test"
    }
  }
}

variables {
  name                       = "aks-test"
  environment                = "dev"
  location                   = "southeastasia"
  resource_group_name        = "rg-test"
  tenant_id                  = "00000000-0000-0000-0000-000000000001"
  vnet_id                    = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet"
  node_subnet_id             = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet/subnets/nodes"
  log_analytics_workspace_id = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log"
  admin_group_object_ids     = ["11111111-1111-1111-1111-111111111111"]
  authorized_ip_ranges       = ["203.0.113.10/32"]
  namespace_reader_groups    = { slo = "22222222-2222-2222-2222-222222222222" }
  system_pool                = { vm_size = "Standard_D2ds_v5", min_count = 1, max_count = 2, os_disk_size_gb = 64 }
  user_pool                  = { vm_size = "Standard_D2ds_v5", min_count = 1, max_count = 3, os_disk_size_gb = 64 }
}

run "identity_and_access" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.local_account_disabled == true
    error_message = "Local accounts must be disabled: the static admin kubeconfig bypasses Entra ID and can't be revoked per user."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled == true
    error_message = "Kubernetes authorization must go through Azure RBAC."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.workload_identity_enabled && azurerm_kubernetes_cluster.this.oidc_issuer_enabled
    error_message = "Workload Identity and the OIDC issuer must both be on."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.identity[0].type == "UserAssigned"
    error_message = "Control plane must use the user-assigned identity so its role assignments exist before the cluster."
  }
  assert {
    condition     = azurerm_role_assignment.control_plane_kubelet.role_definition_name == "Managed Identity Operator"
    error_message = "Control plane needs Managed Identity Operator on the BYO kubelet identity."
  }
  assert {
    condition     = length(azurerm_kubernetes_cluster.this.service_principal) == 0
    error_message = "No service principal with a client secret."
  }
}

run "nodes_are_not_on_the_internet" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].node_public_ip_enabled == false
    error_message = "System pool nodes must not have public IPs."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.user.node_public_ip_enabled == false
    error_message = "User pool nodes must not have public IPs."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.network_profile[0].network_plugin == "azure" && azurerm_kubernetes_cluster.this.network_profile[0].network_plugin_mode == "overlay"
    error_message = "Azure CNI Overlay is required (pods must not consume VNet addresses)."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.network_profile[0].network_policy == "cilium"
    error_message = "A network policy engine must be enabled, or NetworkPolicy objects are silently ignored."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.api_server_access_profile[0].authorized_ip_ranges == toset(["203.0.113.10/32"])
    error_message = "A public API server must only accept the authorized ranges."
  }
}

run "node_hardening" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].only_critical_addons_enabled == true
    error_message = "System pool must be tainted CriticalAddonsOnly so app pods can't starve CoreDNS."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].host_encryption_enabled && azurerm_kubernetes_cluster_node_pool.user.host_encryption_enabled
    error_message = "Encryption at host must be on for both pools."
  }
  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].auto_scaling_enabled && azurerm_kubernetes_cluster_node_pool.user.auto_scaling_enabled
    error_message = "Both pools must autoscale."
  }
  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.user.mode == "User"
    error_message = "Second pool must be a User pool."
  }
}

run "addons_and_logging" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.azure_policy_enabled == true
    error_message = "Azure Policy add-on must be on, or the policy assignments have nothing to enforce them."
  }
  assert {
    condition     = length(azurerm_kubernetes_cluster.this.key_vault_secrets_provider) == 1
    error_message = "The Key Vault CSI Secrets Store driver must be enabled."
  }
  assert {
    condition     = length(azurerm_kubernetes_cluster.this.monitor_metrics) == 1
    error_message = "Managed Prometheus (monitor_metrics) must be enabled."
  }
  assert {
    condition     = contains([for l in azurerm_monitor_diagnostic_setting.aks.enabled_log : l.category], "kube-audit-admin")
    error_message = "Control-plane audit logs (kube-audit-admin) must be shipped."
  }
}

run "namespace_scoped_reader" {
  command = apply # the scope includes the cluster ID, only known after (mocked) apply

  assert {
    condition     = azurerm_role_assignment.namespace_reader["slo"].role_definition_name == "Azure Kubernetes Service RBAC Reader"
    error_message = "App readers get the read-only RBAC role."
  }
  assert {
    condition     = endswith(azurerm_role_assignment.namespace_reader["slo"].scope, "/namespaces/slo")
    error_message = "The reader role must be scoped to the app namespace, not the whole cluster."
  }
}

run "private_cluster" {
  command = plan

  variables {
    private_cluster_enabled = true
    authorized_ip_ranges    = []
    private_dns_zone_id     = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.southeastasia.azmk8s.io"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.private_cluster_enabled && !azurerm_kubernetes_cluster.this.private_cluster_public_fqdn_enabled
    error_message = "Private cluster must have no public FQDN."
  }
  assert {
    condition     = length(azurerm_role_assignment.control_plane_dns) == 1
    error_message = "Control plane needs Private DNS Zone Contributor on the custom zone."
  }
}

# --- The validations must reject unsafe input --------------------------------------------------------

run "rejects_api_server_open_to_internet" {
  command = plan
  variables {
    authorized_ip_ranges = ["203.0.113.10/32", "0.0.0.0/0"]
  }
  expect_failures = [var.authorized_ip_ranges]
}

run "rejects_public_api_server_without_ranges" {
  command = plan
  variables {
    authorized_ip_ranges = []
  }
  expect_failures = [var.authorized_ip_ranges]
}

run "rejects_prod_in_one_zone" {
  command = plan
  variables {
    environment = "prod"
    zones       = ["1"]
  }
  expect_failures = [var.zones]
}

run "rejects_no_admin_group" {
  command = plan
  variables {
    admin_group_object_ids = []
  }
  expect_failures = [var.admin_group_object_ids]
}
