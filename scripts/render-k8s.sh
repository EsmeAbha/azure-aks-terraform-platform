#!/usr/bin/env bash
# Fill the k8s/ manifests with one environment's Terraform outputs and print them.
#   bash scripts/render-k8s.sh dev 0.1.0 | kubectl apply -f -
# Only non-secret values are substituted (client ID, tenant ID, vault name, registry).
set -euo pipefail
env="${1:?usage: render-k8s.sh <dev|prod> <image-tag>}"
tag="${2:?usage: render-k8s.sh <dev|prod> <image-tag>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
tf="${TERRAFORM:-terraform}"

wi="$("$tf" -chdir="$root/envs/$env" output -json workload_identity)"
acr="$("$tf" -chdir="$root/envs/$env" output -raw acr_login_server)"
get() { printf '%s' "$wi" | python -c "import json,sys; print(json.load(sys.stdin)['$1'])"; }

export AZURE_CLIENT_ID="$(get client_id)" AZURE_TENANT_ID="$(get tenant_id)" \
       KEY_VAULT_NAME="$(get key_vault_name)" ACR_LOGIN_SERVER="$acr" IMAGE_TAG="$tag"

for f in namespace serviceaccount secretproviderclass deployment service pdb servicemonitor networkpolicy; do
  echo "---"
  python - "$root/k8s/$f.yaml" <<'PY'
import os, re, sys
text = open(sys.argv[1]).read()
names = {"AZURE_CLIENT_ID", "AZURE_TENANT_ID", "KEY_VAULT_NAME", "ACR_LOGIN_SERVER", "IMAGE_TAG"}
def repl(m):
    if m.group(1) not in names:
        sys.exit(f"unknown placeholder {m.group(0)} in {sys.argv[1]}")
    return os.environ[m.group(1)]
sys.stdout.write(re.sub(r"\$\{([A-Z_]+)\}", repl, text))
PY
done
