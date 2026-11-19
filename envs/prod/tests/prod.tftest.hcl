# The whole prod root (all six modules wired together) planned against mocked azurerm and azuread
# providers. Checks the prod-specific dials and the cross-module wiring.

mock_provider "azurerm" {
  # Data sources are read at plan time, so their mocked values must pass the provider's UUID checks.
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-0000000000aa"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-0000000000bb"
    }
  }
}

mock_provider "azuread" {
  mock_data "azuread_client_config" {
    defaults = {
      tenant_id = "00000000-0000-0000-0000-0000000000aa"
      object_id = "00000000-0000-0000-0000-0000000000bb"
    }
  }
}

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
}

# Values Azure only knows after create, pinned so the wiring can be checked at plan time.
override_resource {
  target          = module.platform.module.aks.azurerm_user_assigned_identity.kubelet
  override_during = plan
  values = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-slo-prod-sea/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-kubelet"
    principal_id = "55555555-5555-5555-5555-555555555555"
    client_id    = "44444444-4444-4444-4444-444444444444"
  }
}

override_resource {
  target          = module.platform.module.aks.azurerm_kubernetes_cluster.this
  override_during = plan
  values = {
    id              = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-slo-prod-sea/providers/Microsoft.ContainerService/managedClusters/aks-slo-prod-sea"
    oidc_issuer_url = "https://southeastasia.oic.prod-aks.azure.com/tenant/aks-slo-prod-sea/"
  }
}

override_resource {
  target          = module.platform.module.registry.azurerm_container_registry.this
  override_during = plan
  values = {
    id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-slo-prod-sea/providers/Microsoft.ContainerRegistry/registries/acrsloprodesm1"
    login_server = "acrsloprodesm1.azurecr.io"
  }
}

run "prod_security_baseline" {
  command = plan

  assert {
    condition     = output.posture.aks.local_account_disabled
    error_message = "Local accounts must be disabled."
  }
  assert {
    condition     = output.posture.aks.azure_rbac_enabled
    error_message = "Azure RBAC for Kubernetes authorization must be on."
  }
  assert {
    condition     = output.posture.aks.workload_identity_enabled && output.posture.aks.oidc_issuer_enabled
    error_message = "Workload Identity and OIDC issuer must be on."
  }
  assert {
    condition     = output.posture.aks.node_public_ip_enabled == false
    error_message = "No node in any pool may have a public IP."
  }
  assert {
    condition     = output.posture.aks.network_plugin == "azure" && output.posture.aks.network_plugin_mode == "overlay"
    error_message = "Azure CNI Overlay."
  }
  assert {
    condition     = output.posture.registry.admin_enabled == false && output.posture.registry.anonymous_pull_enabled == false
    error_message = "ACR admin user and anonymous pull must be disabled."
  }
  assert {
    condition     = output.posture.keyvault.rbac_authorization_enabled && output.posture.keyvault.purge_protection_enabled
    error_message = "Key Vault must use RBAC and purge protection."
  }
}

run "prod_is_zone_redundant" {
  command = plan

  assert {
    condition     = length(output.posture.aks.system_pool_zones) >= 2 && length(output.posture.aks.user_pool_zones) >= 2
    error_message = "prod: both node pools must span at least 2 availability zones."
  }
  assert {
    condition     = output.posture.aks.sku_tier == "Standard"
    error_message = "prod: the API server needs the Standard tier SLA."
  }
}

run "prod_has_no_public_data_or_control_plane" {
  command = plan

  assert {
    condition     = output.posture.aks.private_cluster_enabled
    error_message = "prod: the API server must be private."
  }
  assert {
    condition     = output.posture.registry.public_network_access_enabled == false && output.posture.registry.sku == "Premium"
    error_message = "prod: ACR must be Premium and reachable only through its private endpoint."
  }
  assert {
    condition     = output.posture.keyvault.public_network_access_enabled == false
    error_message = "prod: Key Vault must be private-endpoint only."
  }
  assert {
    condition     = output.posture.policy_effect == "Deny"
    error_message = "prod: Azure Policy must deny, not just audit."
  }
}

run "identities_are_wired_across_modules" {
  command = plan

  assert {
    condition     = output.posture.registry.pull_role_principals["kubelet"].principal_id == "55555555-5555-5555-5555-555555555555"
    error_message = "AcrPull must be granted to the cluster's kubelet identity."
  }
  assert {
    condition     = output.posture.registry.pull_role_principals["kubelet"].role == "AcrPull"
    error_message = "Kubelet gets AcrPull only."
  }
  assert {
    condition     = output.posture.keyvault.federated_issuer == "https://southeastasia.oic.prod-aks.azure.com/tenant/aks-slo-prod-sea/"
    error_message = "The federated credential must trust this cluster's OIDC issuer."
  }
  assert {
    condition     = output.posture.keyvault.federated_subject == "system:serviceaccount:slo:slo-service"
    error_message = "The federated credential must match the service account in k8s/."
  }
  assert {
    condition     = output.posture.allowed_image == "^acrsloprodesm1\\.azurecr\\.io/.+$"
    error_message = "Azure Policy must only allow images from this environment's ACR."
  }
}

run "slo_rules_reach_azure_monitor" {
  command = plan

  assert {
    condition     = contains(output.prometheus_rules["slo-service-alerts"], "SLOErrorBudgetFastBurn") && contains(output.prometheus_rules["slo-service-alerts"], "SLOErrorBudgetSlowBurn")
    error_message = "Both burn-rate alerts must be deployed as Azure Monitor Prometheus rules."
  }
}
