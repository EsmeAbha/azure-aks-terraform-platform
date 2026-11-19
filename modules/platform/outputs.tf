output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "cluster_name" {
  value = module.aks.name
}

output "acr_login_server" {
  value = module.registry.login_server
}

output "grafana_endpoint" {
  value = module.observability.grafana_endpoint
}

# Everything the Kubernetes manifests in k8s/ need. None of it is secret: a client ID and a vault
# name are useless without a token that only the federated service account can obtain.
output "workload_identity" {
  value = {
    client_id       = module.keyvault.workload_client_id
    tenant_id       = data.azurerm_client_config.current.tenant_id
    key_vault_name  = module.keyvault.name
    namespace       = var.app.namespace
    service_account = var.app.service_account
  }
}

output "prometheus_rules" {
  value = module.observability.rule_names
}

output "posture" {
  description = "Planned security settings, asserted by the env tests."
  value = {
    aks           = module.aks.posture
    registry      = module.registry.posture
    keyvault      = module.keyvault.posture
    policy_effect = module.policy.effect
    allowed_image = module.policy.allowed_images_regex
  }
}
