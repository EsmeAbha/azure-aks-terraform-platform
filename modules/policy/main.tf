# Azure Policy for AKS: the add-on (enabled in the aks module) runs Gatekeeper in the cluster and
# syncs these assignments into it. Assignments live in Azure, so compliance shows up in the same
# Policy view as the rest of the subscription, and nobody with only kubectl access can delete them.

variable "cluster_id" {
  type = string
}

variable "effect" {
  description = "Audit (report only) or Deny (admission webhook rejects the pod)."
  type        = string
  validation {
    condition     = contains(["Audit", "Deny"], var.effect)
    error_message = "effect must be Audit or Deny."
  }
}

variable "allowed_registry" {
  description = "ACR login server; containers outside kube-system must come from it."
  type        = string
}

variable "excluded_namespaces" {
  description = "System namespaces managed by AKS add-ons (they run images from mcr.microsoft.com)."
  type        = list(string)
  default     = ["kube-system", "gatekeeper-system", "azure-arc", "azure-extensions-usage-system"]
}

locals {
  # Built-in definitions, IDs checked against github.com/Azure/azure-policy on 2026-11-19.
  pss_restricted_initiative = "/providers/Microsoft.Authorization/policySetDefinitions/42b8ef37-b724-4e24-bbc8-7a7708edfe00" # v2.5.0
  allowed_images_policy     = "/providers/Microsoft.Authorization/policyDefinitions/febd0533-8e55-448f-b837-bd0e06f16469"    # v9.3.0

  # Escape the dots so "myacr.azurecr.io" can't be matched by "myacrXazurecr.io.evil.com".
  allowed_images_regex = "^${replace(var.allowed_registry, ".", "\\.")}/.+$"
}

# Pod Security Standards "restricted": no privileged, no privilege escalation, no host namespaces,
# non-root, dropped capabilities, seccomp, restricted volume types.
resource "azurerm_resource_policy_assignment" "pss_restricted" {
  name                 = "aks-pss-restricted"
  display_name         = "AKS: Pod Security Standards restricted (${var.effect})"
  resource_id          = var.cluster_id
  policy_definition_id = local.pss_restricted_initiative

  parameters = jsonencode({
    effect             = { value = var.effect }
    excludedNamespaces = { value = var.excluded_namespaces }
  })

  non_compliance_message {
    content = "Pods must meet the Kubernetes 'restricted' Pod Security Standard (see k8s-slo-service chart for a compliant example)."
  }
}

resource "azurerm_resource_policy_assignment" "allowed_images" {
  name                 = "aks-allowed-images"
  display_name         = "AKS: images only from ${var.allowed_registry} (${var.effect})"
  resource_id          = var.cluster_id
  policy_definition_id = local.allowed_images_policy

  parameters = jsonencode({
    effect                      = { value = var.effect }
    excludedNamespaces          = { value = var.excluded_namespaces }
    allowedContainerImagesRegex = { value = local.allowed_images_regex }
  })

  non_compliance_message {
    content = "Container images must come from ${var.allowed_registry}."
  }
}

output "allowed_images_regex" {
  value = local.allowed_images_regex
}

output "effect" {
  value = var.effect
}
