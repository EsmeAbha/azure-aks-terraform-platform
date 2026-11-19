#!/usr/bin/env bash
# Prove the terraform tests can fail: break one security property at a time, in a throwaway copy
# of the repo, and require `terraform test` to fail. A test suite that passes no matter what the
# code says is worse than none.
#
#   bash scripts/tests-can-fail.sh            (TERRAFORM=/path/to/terraform to override)
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tf="${TERRAFORM:-terraform}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Windows terraform.exe under Git Bash needs a Windows-style path.
command -v cygpath >/dev/null 2>&1 && work="$(cygpath -m "$work")"
# Re-use downloaded providers across the many inits (~335 MB for azurerm + azuread).
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$root/.tfcache}"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

copy() {
  rm -rf "$work/repo" && mkdir -p "$work/repo"
  cp -r "$root/modules" "$root/envs" "$work/repo/"
  find "$work/repo" -name .terraform -prune -exec rm -rf {} + 2>/dev/null
  find "$work/repo" -name .terraform.lock.hcl -delete
}

# run_tests <dir relative to repo>: prints the summary line, returns terraform test's exit code
run_tests() {
  local d="$work/repo/$1"
  "$tf" -chdir="$d" init -backend=false -input=false -no-color >/dev/null 2>&1 || { echo "init failed in $1"; return 99; }
  local out rc
  out="$("$tf" -chdir="$d" test -no-color 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^(Success|Failure)!' | tail -1
  return $rc
}

# mutate <description> <file> <literal from> <literal to> <test dir>...
caught=0; missed=0
mutate() {
  local desc="$1" file="$2" from="$3" to="$4"; shift 4
  copy
  python - "$work/repo/$file" "$from" "$to" <<'PY' || { echo "MUTATION DID NOT APPLY: $desc"; missed=$((missed+1)); return; }
import sys
p, a, b = sys.argv[1:]
s = open(p, encoding="utf-8").read()
if a not in s:
    sys.exit(1)
open(p, "w", encoding="utf-8").write(s.replace(a, b, 1))
PY
  local d any_fail=0 summary=""
  for d in "$@"; do
    summary="$(run_tests "$d")" || any_fail=1
    summary="$d: ${summary}"
    [ $any_fail -eq 1 ] && break
  done
  if [ $any_fail -eq 1 ]; then
    printf 'caught   %-62s -> %s\n' "$desc" "$summary"; caught=$((caught+1))
  else
    printf 'MISSED   %-62s -> %s\n' "$desc" "$summary"; missed=$((missed+1))
  fi
}

echo "== baseline: unmodified code must pass"
copy
for d in modules/network modules/aks modules/registry modules/keyvault modules/observability modules/policy envs/dev envs/prod; do
  s="$(run_tests "$d")" || { echo "BASELINE FAILS in $d: $s"; exit 1; }
  printf 'pass     %-62s -> %s\n' "$d" "$s"
done

echo "== break one property at a time; each must make a test fail"
mutate "AKS local accounts re-enabled" modules/aks/main.tf \
  'local_account_disabled            = true' 'local_account_disabled            = false' modules/aks
mutate "AKS workload identity off" modules/aks/main.tf \
  'workload_identity_enabled = true' 'workload_identity_enabled = false' modules/aks
mutate "user pool nodes get public IPs" modules/aks/main.tf \
  '  node_public_ip_enabled  = false' '  node_public_ip_enabled  = true' modules/aks
mutate "API server allow-list accepts 0.0.0.0/0" modules/aks/variables.tf \
  '!contains(["0.0.0.0/0", "0.0.0.0/1", "128.0.0.0/1", "*"], c)' 'true' modules/aks
mutate "ACR admin user enabled" modules/registry/main.tf \
  'admin_enabled          = false' 'admin_enabled          = true' modules/registry
mutate "Key Vault purge protection off" modules/keyvault/main.tf \
  'purge_protection_enabled   = true' 'purge_protection_enabled   = false' modules/keyvault
mutate "Key Vault back to access policies" modules/keyvault/main.tf \
  'rbac_authorization_enabled = true' 'rbac_authorization_enabled = false' modules/keyvault
mutate "federated credential trusts the whole namespace" modules/keyvault/main.tf \
  'system:serviceaccount:${var.workload.namespace}:${var.workload.service_account}' 'system:serviceaccount:${var.workload.namespace}:*' modules/keyvault
mutate "fast-burn alert waits 20m instead of 2m" modules/observability/rules/slo-rules.yaml \
  'for: 2m' 'for: 20m' modules/observability
mutate "image regex stops escaping dots" modules/policy/main.tf \
  'replace(var.allowed_registry, ".", "\\.")' 'var.allowed_registry' modules/policy
mutate "prod node pools in a single zone" envs/prod/main.tf \
  'zones                   = ["1", "2", "3"]' 'zones                   = ["1"]' envs/prod
mutate "prod API server made public" envs/prod/main.tf \
  'private_cluster_enabled = true' 'private_cluster_enabled = false
    authorized_ip_ranges    = ["203.0.113.10/32"]' envs/prod
mutate "prod policy downgraded to Audit" envs/prod/main.tf \
  'policy_effect  = "Deny"' 'policy_effect  = "Audit"' envs/prod

echo "== $caught caught, $missed missed"
[ "$missed" -eq 0 ]
