# Kept in its own file: checkov's HCL parser (python-hcl2) can't parse an attribute named `for`,
# which azurerm requires on Prometheus alert rules. Isolating it means only this resource is
# skipped by checkov, not the whole module.

# The SLO recording rules and multi-window burn-rate alerts from k8s-slo-service, evaluated by
# Azure Monitor itself rather than an in-cluster Prometheus. One rule group per file group.
resource "azurerm_monitor_alert_prometheus_rule_group" "slo" {
  for_each            = local.rule_groups
  name                = "${var.name_prefix}-${each.key}"
  location            = var.location
  resource_group_name = var.resource_group_name
  cluster_name        = var.cluster_name
  scopes              = [azurerm_monitor_workspace.this.id]
  interval            = "PT1M"
  rule_group_enabled  = true
  description         = "Generated from ${basename(local.rules_file)} group ${each.key}"
  tags                = var.tags

  dynamic "rule" {
    for_each = each.value
    content {
      record     = try(rule.value.record, null)
      alert      = try(rule.value.alert, null)
      expression = trimspace(rule.value.expr)
      # Prometheus durations (2m, 1h30m) -> ISO 8601 (PT2M, PT1H30M)
      for         = try(rule.value.for, null) == null ? null : "PT${upper(rule.value.for)}"
      severity    = try(local.severity_map[rule.value.labels.severity], null)
      labels      = try(rule.value.labels, null)
      annotations = try(rule.value.annotations, null)
      enabled     = true

      dynamic "action" {
        for_each = try(rule.value.labels.severity, "") == "page" ? [1] : []
        content {
          action_group_id = azurerm_monitor_action_group.page.id
        }
      }

      dynamic "alert_resolution" {
        for_each = try(rule.value.alert, null) == null ? [] : [1]
        content {
          auto_resolved   = true
          time_to_resolve = "PT10M"
        }
      }
    }
  }
}
