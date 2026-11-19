# The whole dev root planned against mocked providers. dev trades some isolation for cost
# (public API server behind an IP allow-list, Standard ACR, Audit-only policy), and these tests
# pin exactly which trades are allowed: identity and secrets settings are the same as prod.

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
  subscription_id    = "00000000-0000-0000-0000-000000000000"
  operator_ip_ranges = ["198.51.100.7/32"]
}

run "dev_keeps_the_identity_baseline" {
  command = plan

  assert {
    condition     = output.posture.aks.local_account_disabled && output.posture.aks.azure_rbac_enabled
    error_message = "dev must still use Entra ID + Azure RBAC only."
  }
  assert {
    condition     = output.posture.aks.workload_identity_enabled && output.posture.aks.oidc_issuer_enabled
    error_message = "dev must use Workload Identity like prod."
  }
  assert {
    condition     = output.posture.aks.node_public_ip_enabled == false
    error_message = "No node may have a public IP, in dev either."
  }
  assert {
    condition     = output.posture.registry.admin_enabled == false && output.posture.registry.anonymous_pull_enabled == false
    error_message = "ACR admin user and anonymous pull must be disabled in dev too."
  }
  assert {
    condition     = output.posture.keyvault.rbac_authorization_enabled && output.posture.keyvault.purge_protection_enabled
    error_message = "Key Vault must use RBAC and purge protection in dev too."
  }
}

run "dev_public_endpoints_are_allow_listed" {
  command = plan

  assert {
    condition     = output.posture.aks.private_cluster_enabled == false && output.posture.aks.authorized_ip_ranges == tolist(["198.51.100.7/32"])
    error_message = "dev API server is public but only for the operator's IP."
  }
  assert {
    condition     = output.posture.keyvault.network_default_action == "Deny"
    error_message = "dev Key Vault firewall must still default to Deny."
  }
  assert {
    condition     = output.posture.policy_effect == "Audit"
    error_message = "dev policy runs in Audit mode."
  }
}

run "dev_rejects_open_api_server" {
  command = plan
  variables {
    operator_ip_ranges = ["0.0.0.0/0"]
  }
  expect_failures = [var.operator_ip_ranges]
}
