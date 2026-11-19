variable "name_prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "cluster_id" {
  description = "AKS cluster whose metrics and logs are collected."
  type        = string
}

variable "cluster_name" {
  description = "Scopes the Prometheus rule groups to this cluster's series."
  type        = string
}

variable "grafana_name" {
  description = "2-23 characters, globally unique within the region."
  type        = string
}

variable "grafana_admin_group_ids" {
  description = "Static keys so for_each works before apply."
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "log_daily_quota_gb" {
  description = "Hard cap on Log Analytics ingestion per day: a log storm costs at most this much."
  type        = number
  default     = 1
}

variable "zone_redundant" {
  type    = bool
  default = false
}

variable "alert_emails" {
  description = "Who gets paged by severity=page alerts."
  type        = map(string)
  default     = {}
}

variable "rules_file" {
  description = "Prometheus rule file (same format promtool and the Prometheus Operator use)."
  type        = string
  default     = null
}

variable "tags" {
  type    = map(string)
  default = {}
}

locals {
  rules_file = coalesce(var.rules_file, "${path.module}/rules/slo-rules.yaml")
  rule_groups = {
    for g in yamldecode(file(local.rules_file)).groups : g.name => g.rules
  }

  # Azure alert severities: 0 critical .. 4 verbose. The rule's own severity label is kept as-is.
  severity_map = { page = 1, ticket = 3 }
}

# --- Logs ---------------------------------------------------------------------------------------

resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  daily_quota_gb      = var.log_daily_quota_gb
  tags                = var.tags

  # Only Entra ID-authenticated agents (the AKS monitoring add-on uses its managed identity)
  # can write; no shared workspace key to leak.
  local_authentication_enabled = false
}

# Container insights over managed identity needs its own data collection rule.
# Only the three tables the runbook uses; perf counters come from Prometheus instead.
resource "azurerm_monitor_data_collection_rule" "container_insights" {
  name                = "dcr-${var.name_prefix}-ci"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  destinations {
    log_analytics {
      name                  = "ciworkspace"
      workspace_resource_id = azurerm_log_analytics_workspace.this.id
    }
  }

  data_flow {
    streams      = ["Microsoft-ContainerLogV2", "Microsoft-KubeEvents", "Microsoft-KubePodInventory"]
    destinations = ["ciworkspace"]
  }

  data_sources {
    extension {
      name           = "ContainerInsightsExtension"
      extension_name = "ContainerInsights"
      streams        = ["Microsoft-ContainerLogV2", "Microsoft-KubeEvents", "Microsoft-KubePodInventory"]
      extension_json = jsonencode({
        dataCollectionSettings = {
          interval               = "1m"
          namespaceFilteringMode = "Off"
          enableContainerLogV2   = true
        }
      })
    }
  }
}

resource "azurerm_monitor_data_collection_rule_association" "container_insights" {
  name                    = "ContainerInsightsExtension"
  target_resource_id      = var.cluster_id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.container_insights.id
}

# --- Metrics: Azure Monitor managed Prometheus -----------------------------------------------------

resource "azurerm_monitor_workspace" "this" {
  name                = "amw-${var.name_prefix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_monitor_data_collection_endpoint" "prometheus" {
  name                = "dce-${var.name_prefix}-prom"
  location            = var.location
  resource_group_name = var.resource_group_name
  kind                = "Linux"
  tags                = var.tags
}

resource "azurerm_monitor_data_collection_rule" "prometheus" {
  name                        = "dcr-${var.name_prefix}-prom"
  location                    = var.location
  resource_group_name         = var.resource_group_name
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.prometheus.id
  kind                        = "Linux"
  tags                        = var.tags

  destinations {
    monitor_account {
      name               = "amw"
      monitor_account_id = azurerm_monitor_workspace.this.id
    }
  }

  data_flow {
    streams      = ["Microsoft-PrometheusMetrics"]
    destinations = ["amw"]
  }

  data_sources {
    prometheus_forwarder {
      name    = "PrometheusDataSource"
      streams = ["Microsoft-PrometheusMetrics"]
    }
  }
}

resource "azurerm_monitor_data_collection_rule_association" "prometheus" {
  name                    = "dcra-${var.name_prefix}-prom"
  target_resource_id      = var.cluster_id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.prometheus.id
}

# The agent finds its ingestion endpoint through this association; the name is fixed by Azure.
resource "azurerm_monitor_data_collection_rule_association" "prometheus_endpoint" {
  name                        = "configurationAccessEndpoint"
  target_resource_id          = var.cluster_id
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.prometheus.id
}

# --- Alerting -------------------------------------------------------------------------------------

resource "azurerm_monitor_action_group" "page" {
  name                = "ag-${var.name_prefix}-page"
  resource_group_name = var.resource_group_name
  short_name          = "slo-page"
  tags                = var.tags

  dynamic "email_receiver" {
    for_each = var.alert_emails
    content {
      name                    = email_receiver.key
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }
}

# --- Dashboards: Azure Managed Grafana ------------------------------------------------------------

resource "azurerm_dashboard_grafana" "this" {
  name                  = var.grafana_name
  location              = var.location
  resource_group_name   = var.resource_group_name
  grafana_major_version = "12"
  sku                   = "Standard"
  tags                  = var.tags

  api_key_enabled         = false # people sign in with Entra ID; no long-lived API keys
  zone_redundancy_enabled = var.zone_redundant

  identity {
    type = "SystemAssigned"
  }

  azure_monitor_workspace_integrations {
    resource_id = azurerm_monitor_workspace.this.id
  }
}

# Grafana reads metrics with its own identity, read-only, and only from this workspace.
resource "azurerm_role_assignment" "grafana_reads_metrics" {
  scope                = azurerm_monitor_workspace.this.id
  role_definition_name = "Monitoring Data Reader"
  principal_id         = azurerm_dashboard_grafana.this.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "grafana_admins" {
  for_each             = var.grafana_admin_group_ids
  scope                = azurerm_dashboard_grafana.this.id
  role_definition_name = "Grafana Admin"
  principal_id         = each.value
  principal_type       = "Group"
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.this.id
}

output "monitor_workspace_id" {
  value = azurerm_monitor_workspace.this.id
}

output "grafana_endpoint" {
  value = azurerm_dashboard_grafana.this.endpoint
}

output "rule_names" {
  description = "Every recording rule and alert loaded into Azure Monitor, by group."
  value = {
    for g, rules in local.rule_groups : g => [for r in rules : try(r.alert, r.record)]
  }
}
