mock_provider "azurerm" {}

variables {
  name_prefix             = "slo-test"
  location                = "southeastasia"
  resource_group_name     = "rg-test"
  cluster_id              = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.ContainerService/managedClusters/aks-test"
  cluster_name            = "aks-test"
  grafana_name            = "graf-test"
  grafana_admin_group_ids = { admins = "11111111-1111-1111-1111-111111111111" }
  alert_emails            = { oncall = "oncall@example.com" }
}

run "slo_rules_are_loaded_from_the_service_rule_file" {
  command = plan

  assert {
    condition     = length(azurerm_monitor_alert_prometheus_rule_group.slo) == 2
    error_message = "Both rule groups (recording + alerts) from slo-rules.yaml must become Azure rule groups."
  }
  assert {
    condition     = length(azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-recording"].rule) == 5
    error_message = "All 5 recording rules must be loaded."
  }
  assert {
    condition = toset([for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r.alert]) == toset([
      "SLOErrorBudgetFastBurn", "SLOErrorBudgetSlowBurn", "SLOLatencyP95High", "SLOServiceMetricsAbsent",
    ])
    error_message = "All 4 SLO alerts must be loaded."
  }
  assert {
    condition     = alltrue([for g in azurerm_monitor_alert_prometheus_rule_group.slo : g.cluster_name == "aks-test" && g.rule_group_enabled])
    error_message = "Rule groups must be enabled and scoped to this cluster."
  }
}

run "burn_rate_alerts_keep_their_semantics" {
  command = plan

  # The fast-burn alert: both windows above 14.4x the 0.5% budget, for 2 minutes, pages someone.
  assert {
    condition = one([
      for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r
      if r.alert == "SLOErrorBudgetFastBurn"
    ]).for == "PT2M"
    error_message = "for: 2m must become PT2M."
  }
  assert {
    condition = strcontains(one([
      for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r
      if r.alert == "SLOErrorBudgetFastBurn"
    ]).expression, "slo:request_errors:ratio_rate1h > (14.4 * 0.005)")
    error_message = "Fast-burn expression must be the 1h window at 14.4x the budget."
  }
  assert {
    condition = length(one([
      for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r
      if r.alert == "SLOErrorBudgetFastBurn"
    ]).action) == 1
    error_message = "severity=page alerts must notify the action group."
  }
  assert {
    condition = length(one([
      for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r
      if r.alert == "SLOErrorBudgetSlowBurn"
    ]).action) == 0
    error_message = "severity=ticket alerts must not page."
  }
  assert {
    condition = one([
      for r in azurerm_monitor_alert_prometheus_rule_group.slo["slo-service-alerts"].rule : r
      if r.alert == "SLOErrorBudgetSlowBurn"
    ]).for == "PT15M"
    error_message = "for: 15m must become PT15M."
  }
}

run "metrics_pipeline_is_wired" {
  command = plan

  assert {
    condition     = azurerm_monitor_data_collection_rule.prometheus.data_flow[0].streams == tolist(["Microsoft-PrometheusMetrics"])
    error_message = "Prometheus DCR must forward the PrometheusMetrics stream."
  }
  assert {
    condition     = azurerm_monitor_data_collection_rule_association.prometheus_endpoint.name == "configurationAccessEndpoint"
    error_message = "The endpoint association name is fixed by Azure; anything else and the agent can't find its config."
  }
  assert {
    condition     = azurerm_monitor_data_collection_rule_association.prometheus.target_resource_id == var.cluster_id
    error_message = "DCR must be associated with the cluster."
  }
}

run "no_shared_keys" {
  command = plan

  assert {
    condition     = azurerm_log_analytics_workspace.this.local_authentication_enabled == false
    error_message = "Log Analytics must only accept Entra ID-authenticated ingestion."
  }
  assert {
    condition     = azurerm_dashboard_grafana.this.api_key_enabled == false
    error_message = "Grafana API keys must be disabled."
  }
  assert {
    condition     = azurerm_role_assignment.grafana_reads_metrics.role_definition_name == "Monitoring Data Reader"
    error_message = "Grafana's identity gets read-only access to metrics."
  }
  assert {
    condition     = azurerm_log_analytics_workspace.this.daily_quota_gb == 1
    error_message = "Ingestion must be capped."
  }
}
