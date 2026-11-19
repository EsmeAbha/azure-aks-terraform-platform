mock_provider "azurerm" {}

variables {
  cluster_id       = "/subscriptions/0000/resourceGroups/rg-test/providers/Microsoft.ContainerService/managedClusters/aks-test"
  effect           = "Deny"
  allowed_registry = "acrslotest01.azurecr.io"
}

run "deny_mode_assigns_both" {
  command = plan

  assert {
    condition     = jsondecode(azurerm_resource_policy_assignment.pss_restricted.parameters).effect.value == "Deny"
    error_message = "Pod Security restricted must be assigned with the requested effect."
  }
  assert {
    condition     = endswith(azurerm_resource_policy_assignment.pss_restricted.policy_definition_id, "/policySetDefinitions/42b8ef37-b724-4e24-bbc8-7a7708edfe00")
    error_message = "Must use the built-in 'restricted' initiative."
  }
  assert {
    condition     = jsondecode(azurerm_resource_policy_assignment.allowed_images.parameters).effect.value == "Deny"
    error_message = "Allowed-images must use the requested effect."
  }
}

run "image_regex_is_anchored_and_escaped" {
  command = plan

  assert {
    condition     = output.allowed_images_regex == "^acrslotest01\\.azurecr\\.io/.+$"
    error_message = "Regex must be anchored with the dots escaped."
  }
  # Evaluate the regex the way Gatekeeper would (RE2 in both Go and Terraform).
  assert {
    condition     = can(regex(output.allowed_images_regex, "acrslotest01.azurecr.io/slo-service@sha256:abc"))
    error_message = "Our registry must match."
  }
  assert {
    condition     = !can(regex(output.allowed_images_regex, "acrslotest01Xazurecr.io/x")) && !can(regex(output.allowed_images_regex, "evil.io/acrslotest01.azurecr.io/x")) && !can(regex(output.allowed_images_regex, "docker.io/library/nginx"))
    error_message = "Look-alike and foreign registries must not match."
  }
}

run "rejects_unknown_effect" {
  command = plan
  variables {
    effect = "Disabled"
  }
  expect_failures = [var.effect]
}
