# Control-plane identity is user-assigned so its role assignments (VNet, private DNS zone) can
# exist *before* the cluster is created, which AKS needs for a BYO VNet and a custom DNS zone.
resource "azurerm_user_assigned_identity" "control_plane" {
  name                = "id-${var.name}-control-plane"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# Kubelet identity is also pre-created ("bring your own"), so the AcrPull assignment in the registry
# module exists before the first node tries to pull, and survives a cluster rebuild.
resource "azurerm_user_assigned_identity" "kubelet" {
  name                = "id-${var.name}-kubelet"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# AKS requires the control plane to be able to assign the kubelet identity to the node VMs.
resource "azurerm_role_assignment" "control_plane_kubelet" {
  scope                = azurerm_user_assigned_identity.kubelet.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "control_plane_network" {
  scope                = var.vnet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "control_plane_dns" {
  count                = var.private_cluster_enabled ? 1 : 0
  scope                = var.private_dns_zone_id
  role_definition_name = "Private DNS Zone Contributor"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_kubernetes_cluster" "this" {
  # checkov can't resolve values passed through the env roots' object variables, so these are
  # checked by terraform test instead (see README, "checkov findings"):
  #checkov:skip=CKV_AZURE_227:host_encryption_enabled = var (default true); asserted by aks test node_hardening
  #checkov:skip=CKV_AZURE_115:private in prod (asserted by prod test); dev is public behind authorized_ip_ranges
  #checkov:skip=CKV_AZURE_170:Standard (paid, SLA) in prod (asserted by prod test); Free in dev to save cost
  #checkov:skip=CKV_AZURE_117:no customer-managed disk keys; OS disks are ephemeral on host-encrypted temp disks, no PVs. See README Limits
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  kubernetes_version  = var.kubernetes_version
  sku_tier            = var.sku_tier
  tags                = var.tags

  dns_prefix                 = var.private_cluster_enabled ? null : var.name
  dns_prefix_private_cluster = var.private_cluster_enabled ? var.name : null

  # --- Identity and access --------------------------------------------------------------------
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.control_plane.id]
  }

  kubelet_identity {
    user_assigned_identity_id = azurerm_user_assigned_identity.kubelet.id
    client_id                 = azurerm_user_assigned_identity.kubelet.client_id
    object_id                 = azurerm_user_assigned_identity.kubelet.principal_id
  }

  # No static admin kubeconfig: every kubectl call carries an Entra ID token checked by Azure RBAC.
  local_account_disabled            = true
  role_based_access_control_enabled = true
  azure_active_directory_role_based_access_control {
    tenant_id              = var.tenant_id
    azure_rbac_enabled     = true
    admin_group_object_ids = var.admin_group_object_ids
  }

  # Pods get Entra tokens by exchanging their service-account token (OIDC federation).
  # No client secrets, and no node-level identity shared by every pod on the node.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # --- API server exposure --------------------------------------------------------------------
  private_cluster_enabled             = var.private_cluster_enabled
  private_dns_zone_id                 = var.private_cluster_enabled ? var.private_dns_zone_id : null
  private_cluster_public_fqdn_enabled = false

  dynamic "api_server_access_profile" {
    for_each = var.private_cluster_enabled ? [] : [1]
    content {
      authorized_ip_ranges = var.authorized_ip_ranges
    }
  }

  # --- Networking -----------------------------------------------------------------------------
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    pod_cidr            = var.pod_cidr
    service_cidr        = var.service_cidr
    dns_service_ip      = var.dns_service_ip
    load_balancer_sku   = "standard"
    outbound_type       = var.outbound_type

    dynamic "nat_gateway_profile" {
      for_each = var.outbound_type == "managedNATGateway" ? [1] : []
      content {
        managed_outbound_ip_count = 1
        idle_timeout_in_minutes   = 4
      }
    }
  }

  # --- Node pools -----------------------------------------------------------------------------
  node_provisioning_profile {
    mode = "Manual" # pools are declared explicitly below; Node Auto Provisioning stays off
  }

  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_pool.vm_size
    zones                        = var.zones
    vnet_subnet_id               = var.node_subnet_id
    auto_scaling_enabled         = true
    min_count                    = var.system_pool.min_count
    max_count                    = var.system_pool.max_count
    only_critical_addons_enabled = true # CriticalAddonsOnly taint: app pods go to the user pool
    node_public_ip_enabled       = false
    host_encryption_enabled      = var.host_encryption_enabled
    os_sku                       = "AzureLinux"
    os_disk_type                 = "Ephemeral"
    os_disk_size_gb              = var.system_pool.os_disk_size_gb
    max_pods                     = 110
    temporary_name_for_rotation  = "systemtmp"
    tags                         = var.tags

    upgrade_settings {
      max_surge                     = "33%"
      drain_timeout_in_minutes      = 30
      node_soak_duration_in_minutes = 0
    }
  }

  auto_scaler_profile {
    balance_similar_node_groups      = true # keep zones even when scaling
    expander                         = "least-waste"
    scale_down_unneeded              = "10m"
    scale_down_utilization_threshold = "0.5"
    skip_nodes_with_local_storage    = false
  }

  # --- Upgrades -------------------------------------------------------------------------------
  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  maintenance_window_auto_upgrade {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Sunday"
    start_time  = "02:00"
    utc_offset  = "+00:00"
    duration    = 4
  }

  maintenance_window_node_os {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Saturday"
    start_time  = "02:00"
    utc_offset  = "+00:00"
    duration    = 4
  }

  # --- Add-ons --------------------------------------------------------------------------------
  key_vault_secrets_provider {
    secret_rotation_enabled  = true
    secret_rotation_interval = "2m"
  }

  azure_policy_enabled         = true
  image_cleaner_enabled        = true
  image_cleaner_interval_hours = 48

  oms_agent {
    log_analytics_workspace_id      = var.log_analytics_workspace_id
    msi_auth_for_monitoring_enabled = true
  }

  # Turns on the managed Prometheus agent (ama-metrics). Where samples go is decided by the data
  # collection rule that the observability module associates with this cluster.
  monitor_metrics {}

  dynamic "microsoft_defender" {
    for_each = var.defender_enabled ? [1] : []
    content {
      log_analytics_workspace_id = var.log_analytics_workspace_id
    }
  }

  lifecycle {
    # The cluster autoscaler owns node counts.
    ignore_changes = [default_node_pool[0].node_count]
  }

  depends_on = [
    azurerm_role_assignment.control_plane_kubelet,
    azurerm_role_assignment.control_plane_network,
    azurerm_role_assignment.control_plane_dns,
  ]
}

resource "azurerm_kubernetes_cluster_node_pool" "user" {
  #checkov:skip=CKV_AZURE_227:host_encryption_enabled = var (default true); asserted by aks test node_hardening
  name                    = "user"
  kubernetes_cluster_id   = azurerm_kubernetes_cluster.this.id
  mode                    = "User"
  vm_size                 = var.user_pool.vm_size
  zones                   = var.zones
  vnet_subnet_id          = var.node_subnet_id
  auto_scaling_enabled    = true
  min_count               = var.user_pool.min_count
  max_count               = var.user_pool.max_count
  node_public_ip_enabled  = false
  host_encryption_enabled = var.host_encryption_enabled
  os_sku                  = "AzureLinux"
  os_disk_type            = "Ephemeral"
  os_disk_size_gb         = var.user_pool.os_disk_size_gb
  max_pods                = 110
  orchestrator_version    = var.kubernetes_version

  temporary_name_for_rotation = "usertmp"
  tags                        = var.tags

  upgrade_settings {
    max_surge                = "33%"
    drain_timeout_in_minutes = 30
  }

  lifecycle {
    ignore_changes = [node_count]
  }
}

# --- Entra ID RBAC inside the cluster ---------------------------------------------------------
# "Cluster User Role" only lets someone download a kubeconfig, which holds no credentials when
# local accounts are off. What they can do inside comes from the namespace-scoped RBAC role.

resource "azurerm_role_assignment" "namespace_reader_kubeconfig" {
  for_each             = var.namespace_reader_groups
  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = each.value
  principal_type       = "Group"
}

resource "azurerm_role_assignment" "namespace_reader" {
  for_each             = var.namespace_reader_groups
  scope                = "${azurerm_kubernetes_cluster.this.id}/namespaces/${each.key}"
  role_definition_name = "Azure Kubernetes Service RBAC Reader"
  principal_id         = each.value
  principal_type       = "Group"
}

# --- Control-plane logs -------------------------------------------------------------------------
# kube-audit-admin is the audit log without get/list: who changed what, at a fraction of the volume.

resource "azurerm_monitor_diagnostic_setting" "aks" {
  name                           = "diag-${var.name}"
  target_resource_id             = azurerm_kubernetes_cluster.this.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "kube-audit-admin"
  }
  enabled_log {
    category = "guard" # Entra ID authentication decisions
  }
  enabled_log {
    category = "cluster-autoscaler"
  }
}
