#!/usr/bin/env bash
# Schema-check k8s/ with kubeconform. Placeholders are filled with example values (they are
# plain strings to the schema, so any value works); CRDs (SecretProviderClass, the Azure
# ServiceMonitor) are checked against the datreeio CRDs-catalog schemas.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
kubeconform="${KUBECONFORM:-kubeconform}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

for f in "$root"/k8s/*.yaml; do
  [ "$(basename "$f")" = kustomization.yaml ] && continue
  sed -e 's/\${AZURE_CLIENT_ID}/00000000-0000-0000-0000-000000000001/g' \
      -e 's/\${AZURE_TENANT_ID}/00000000-0000-0000-0000-000000000002/g' \
      -e 's/\${KEY_VAULT_NAME}/kv-example/g' \
      -e 's/\${ACR_LOGIN_SERVER}/acrexample.azurecr.io/g' \
      -e 's/\${IMAGE_TAG}/0.1.0/g' "$f" > "$out/$(basename "$f")"
  if grep -n '\${' "$out/$(basename "$f")"; then echo "unfilled placeholder in $f"; exit 1; fi
done

"$kubeconform" -strict -summary -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  "$out"
