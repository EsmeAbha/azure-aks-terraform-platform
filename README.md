# azure-aks-terraform-platform

**An AKS platform where no credential exists to be stolen.** Nobody has a static kubeconfig, the registry has no password, the app has no client secret, and Log Analytics has no shared key. Every caller (a person running kubectl, a node pulling an image, a pod reading a secret, Grafana reading metrics) is an Entra ID identity holding one narrowly scoped Azure role. That's what this Terraform builds: VNet, AKS, ACR, Key Vault, managed Prometheus/Grafana and Azure Policy, in `dev` and `prod`, to host [k8s-slo-service](https://github.com/EsmeAbha/k8s-slo-service) with its SLO burn-rate alerts evaluated by Azure Monitor.

The Terraform uses azurerm **5.14** and azuread **3.10** (the current majors) on Terraform 1.17. Every module has `terraform test` suites running against mocked providers, and a script breaks 13 security properties one at a time to show each break gets caught.

**Status:** validated and tested locally, without an Azure account (results below). **It has never been applied to a real subscription.** See [Limits](#limits).

## Architecture

```text
 Entra ID ─────────────────────────────────────────────────────────────────────────────────────────
   groups: aks-<env>-cluster-admins (cluster-admin, Grafana Admin, Key Vault Secrets Officer)
           aks-<env>-slo-readers    (kubeconfig + RBAC Reader on namespace "slo" only)
   managed identities: control plane │ kubelet (AcrPull) │ id-slo-service (Key Vault Secrets User)
                                                                  ▲ federated credential:
                                                                  │ issuer = this cluster's OIDC URL
                                                                  │ subject = system:serviceaccount:slo:slo-service
 VNet 10.x.0.0/16 ────────────────────────────────────────────────┼────────────────────────────────
  snet-aks-nodes /22  (NSG: deny Internet inbound, no default outbound access)
  ┌─ AKS (Azure CNI Overlay + Cilium; pods on 192.168.0.0/16, not VNet IPs) ─────────────────────┐
  │  system pool (CriticalAddonsOnly)    user pool  (autoscaled, zones 1-3 in prod, no public IPs)│
  │  pod slo/slo-service ─ SA token ─► Entra token exchange ─► CSI driver mounts the KV secret     │
  │  add-ons: Key Vault CSI · Azure Policy (Gatekeeper) · ama-metrics · ama-logs · image cleaner   │
  │  API server: prod = private (privatelink.southeastasia.azmk8s.io); dev = public, IP allow-list │
  └───────────────────────────────────────────────────────────────────────────────────────────────┘
  snet-private-endpoints /24  (NSG: only 443 from the node subnet)
     ├─ pe-acr ──► ACR Premium (prod)   admin user off, anonymous pull off, public access off
     └─ pe-kv  ──► Key Vault            RBAC mode, purge protection, firewall default Deny
 Azure Monitor ───────────────────────────────────────────────────────────────────────────────────
   ama-metrics ─► DCE/DCR ─► Monitor workspace ─► Prometheus rule groups (slo-rules.yaml) ─► page action group
                                              └─► Managed Grafana (Entra sign-in, no API keys)
   ama-logs ─► DCR (ContainerLogV2, KubeEvents, KubePodInventory) ─► Log Analytics (no shared key, daily cap)
   AKS diagnostic setting ─► kube-audit-admin, guard, cluster-autoscaler ─► Log Analytics
 Azure Policy on the cluster: Pod Security "restricted" initiative + "images only from <this ACR>"
```

## What's in it

| Path | What |
|---|---|
| `modules/network` | VNet, node and private-endpoint subnets, two NSGs, Private DNS zones for ACR, Key Vault and (when private) the AKS API server, all linked to the VNet |
| `modules/aks` | The cluster: Overlay + Cilium, system and user pools with autoscaling, Workload Identity + OIDC issuer, Entra ID + Azure RBAC with local accounts disabled, private or IP-allow-listed API server, BYO control-plane and kubelet identities, maintenance windows, namespace-scoped reader RBAC, control-plane audit logs |
| `modules/registry` | ACR, no admin user, AcrPull for the kubelet identity, Premium private endpoint in prod |
| `modules/keyvault` | Key Vault in RBAC mode with purge protection and a private endpoint, the app's user-assigned identity, its **federated credential** for `slo/slo-service`, and `Key Vault Secrets User` on the vault |
| `modules/observability` | Log Analytics, container-insights DCR, Azure Monitor workspace, managed-Prometheus DCE/DCR and associations, **`slo-rules.yaml` turned into Azure Monitor Prometheus rule groups**, an action group, Managed Grafana |
| `modules/policy` | Azure Policy assignments on the cluster: Pod Security Standards *restricted* and "allowed images" (this ACR only), Audit in dev, Deny in prod |
| `modules/platform` | Wires one environment together and creates the two Entra ID groups (azuread provider) |
| `envs/dev`, `envs/prod` | Thin roots: azurerm backend, provider config, the per-env dials. Each has its own tests |
| `k8s/` | The service deployed with Workload Identity: ServiceAccount, SecretProviderClass, Deployment, NetworkPolicy, an `azmonitoring.coreos.com` ServiceMonitor |
| `scripts/` | `tests-can-fail.sh` (break things, expect failures), `check-manifests.sh` (kubeconform), `render-k8s.sh` (fill manifests from `terraform output`) |
| `docs/cost.md` | Monthly cost per env from Azure list prices, dated |

## What each choice prevents

| Choice | Without it | Where | Tested by |
|---|---|---|---|
| `local_account_disabled = true` + Azure RBAC | `az aks get-credentials --admin` gives anyone with that one ARM permission a cluster-admin certificate. It doesn't expire for years, can't be revoked per user, and isn't tied to a person in the audit log | `modules/aks` | aks `identity_and_access`; prod/dev baselines; can-fail #1 |
| Workload Identity (OIDC federation) | Apps carry a client secret in a Kubernetes Secret, or every pod on a node shares the node's managed identity | `modules/aks`, `modules/keyvault` | aks, keyvault, prod `identities_are_wired_across_modules`; can-fail #2 |
| Federated subject pinned to `system:serviceaccount:slo:slo-service` | Any pod in the namespace (or a wildcard) could become the app's identity | `modules/keyvault` | keyvault `federation_is_pinned...`; can-fail #8 |
| Key Vault RBAC mode, `Secrets User` only | Access policies grant per-vault permission sets outside Azure RBAC, PIM and scoping; the app could list or write secrets | `modules/keyvault` | keyvault `vault_hardening`, `app_can_only_read_secrets`; can-fail #7 |
| Purge protection | A compromised Owner token can delete *and purge* the vault, and the secrets are gone for good | `modules/keyvault` | keyvault, prod, dev; can-fail #6 |
| ACR admin user and anonymous pull off; kubelet gets **AcrPull only** | One shared registry password that can push; anyone can pull your images | `modules/registry` | registry `no_shared_credentials`, `kubelet_gets_pull_only`; can-fail #5 |
| BYO kubelet identity | AcrPull can only be granted after the cluster exists, so the first nodes race the role assignment, and a cluster rebuild changes the identity | `modules/aks` | aks `identity_and_access` |
| No public IPs on nodes; NSG denies Internet inbound; no default outbound access | Every node is an internet-facing host | `modules/aks`, `modules/network` | aks `nodes_are_not_on_the_internet`, network; can-fail #3 |
| Private API server (prod) / authorized IP ranges (dev), with `0.0.0.0/0` rejected by validation | The Kubernetes API is open to the internet, one CVE away from a breach | `modules/aks` | aks `rejects_*`, dev `dev_rejects_open_api_server`, prod; can-fail #4, #12 |
| Private endpoints + Private DNS for ACR and Key Vault, public access off (prod) | Secrets and images are fetched over public endpoints that any internet host can try | `modules/registry`, `modules/keyvault`, `modules/network` | registry `premium_private`, keyvault, prod |
| Azure Policy: PSS *restricted* + images only from this ACR, **Deny** in prod | A privileged pod, a hostPath mount or `docker.io/anything` gets admitted | `modules/policy` | policy (regex tested against look-alike registries); prod; can-fail #10, #13 |
| Escaped, anchored image regex | `acrX.azurecr.io.evil.com/x` matches an unescaped `acr.azurecr.io` pattern | `modules/policy` | policy `image_regex_is_anchored_and_escaped`; can-fail #10 |
| `local_authentication_enabled = false` (Log Analytics), Grafana API keys off | A leaked workspace key lets anyone write fake logs; a Grafana API key outlives its owner | `modules/observability` | observability `no_shared_keys` |
| ≥2 zones enforced for prod by variable validation | One zone outage takes all nodes | `modules/aks` | aks `rejects_prod_in_one_zone`; prod `prod_is_zone_redundant`; can-fail #11 |
| Log Analytics daily cap | A log storm becomes a bill | `modules/observability` | observability `no_shared_keys` |

## The SLO alerts, moved to Azure Monitor

`modules/observability/rules/slo-rules.yaml` is k8s-slo-service's `chart/files/slo-rules.yaml`, copied byte-for-byte. Terraform `yamldecode`s it and creates one `azurerm_monitor_alert_prometheus_rule_group` per group. So the 5 recording rules and 4 alerts that promtool tests in that repo are the same rules Azure Monitor evaluates here:

- `for: 2m` becomes ISO 8601 `PT2M`.
- `severity: page` becomes Azure severity 1 and is routed to the paging action group; `ticket` becomes severity 3 with no action.
- Each group is scoped to the cluster with `cluster_name`.

The tests check that the conversion keeps the semantics: the 14.4× fast-burn expression, `PT2M`, `PT15M`, and which alerts page.

Two things differ from the in-cluster setup. Azure's managed Prometheus reads `azmonitoring.coreos.com/v1` ServiceMonitors, not `monitoring.coreos.com`, so `k8s/servicemonitor.yaml` uses that group. And there is no in-cluster Prometheus or Alertmanager to run.

## Measured results

Windows 11, Git Bash, Terraform 1.17.2, azurerm 5.14.0, azuread 3.10.0, tflint 0.66.0 + azurerm ruleset 0.33.0, checkov 3.4.6, kubeconform 0.8.0. Measured 2026-11-19. **No Azure credentials were present for any of it.**

**Format and validate:**

```text
$ terraform fmt -check -recursive                      # no output, exit 0
$ terraform -chdir=envs/dev  init -backend=false && terraform -chdir=envs/dev  validate
Success! The configuration is valid.
$ terraform -chdir=envs/prod init -backend=false && terraform -chdir=envs/prod validate
Success! The configuration is valid.
```

**`terraform test` with `mock_provider`:** 37 runs, 100 assertions and 7 `expect_failures` (inputs that must be rejected), all passing:

```text
modules/network        Success! 3 passed, 0 failed.
modules/aks            Success! 10 passed, 0 failed.
modules/registry       Success! 5 passed, 0 failed.
modules/keyvault       Success! 4 passed, 0 failed.
modules/observability  Success! 4 passed, 0 failed.
modules/policy         Success! 3 passed, 0 failed.
envs/dev               Success! 3 passed, 0 failed.
envs/prod              Success! 5 passed, 0 failed.
```

Module tests assert on resource arguments directly. Env tests plan the whole root (all six modules) and assert on a `posture` output built from the planned resource values. Three things about mocking were needed to make this work, and are worth knowing:

- Mocked data sources return random strings, and the real provider's UUID validators still run. So `azurerm_client_config` and `azuread_client_config` get `mock_data` defaults.
- Values that only Azure knows after create (kubelet principal ID, OIDC issuer URL, ACR login server) are pinned with `override_resource { override_during = plan }`. That lets prod's test check the wiring across modules at plan time: AcrPull goes to the kubelet identity, the federated credential trusts *this* cluster's issuer, and Policy allows *this* ACR.
- The kubelet identity started out AKS-generated. Its `kubelet_identity[0]` is empty in a mocked plan, which surfaced as a test error. Moving to a BYO kubelet identity fixed the test and is the better production design anyway (see the table above).

**The tests can fail** (`scripts/tests-can-fail.sh`). It copies the repo, breaks one property at a time and requires `terraform test` to fail. Each edit is checked to have applied, so a typo in the script can't "pass" for the wrong reason:

```text
$ bash scripts/tests-can-fail.sh
== baseline: unmodified code must pass  (8 suites, all pass)
== break one property at a time; each must make a test fail
caught   AKS local accounts re-enabled                                  -> modules/aks: Failure! 9 passed, 1 failed.
caught   AKS workload identity off                                      -> modules/aks: Failure! 9 passed, 1 failed.
caught   user pool nodes get public IPs                                 -> modules/aks: Failure! 9 passed, 1 failed.
caught   API server allow-list accepts 0.0.0.0/0                        -> modules/aks: Failure! 6 passed, 1 failed, 3 skipped.
caught   ACR admin user enabled                                         -> modules/registry: Failure! 4 passed, 1 failed.
caught   Key Vault purge protection off                                 -> modules/keyvault: Failure! 3 passed, 1 failed.
caught   Key Vault back to access policies                              -> modules/keyvault: Failure! 3 passed, 1 failed.
caught   federated credential trusts the whole namespace                -> modules/keyvault: Failure! 3 passed, 1 failed.
caught   fast-burn alert waits 20m instead of 2m                        -> modules/observability: Failure! 3 passed, 1 failed.
caught   image regex stops escaping dots                                -> modules/policy: Failure! 2 passed, 1 failed.
caught   prod node pools in a single zone                               -> envs/prod: Failure! 0 passed, 1 failed, 4 skipped.
caught   prod API server made public                                    -> envs/prod: Failure! 4 passed, 1 failed.
caught   prod policy downgraded to Audit                                -> envs/prod: Failure! 4 passed, 1 failed.
== 13 caught, 0 missed
# 13 mutations, ~6 min on this laptop (each one re-inits Terraform in a fresh copy)
```

**tflint** (terraform recommended preset + azurerm ruleset, `--recursive`): one finding, `azurerm_resources_missing_prevent_destroy` on the Key Vault. It's justified and suppressed inline. Soft delete plus purge protection already make a destroyed vault recoverable for 7/90 days, and `prevent_destroy` can't vary per environment, so it would block routine dev teardown. After that, 0 issues.

**checkov** (run per env root): `Passed checks: 37, Failed checks: 0, Skipped checks: 12, Parsing errors: 1`. Before the inline skips it reported 9 to 11 failures. Each is in the table below. The parsing error is real and is explained there too.

| Check | Verdict |
|---|---|
| CKV_AZURE_227 encryption at host (cluster, user pool) | **False positive.** `host_encryption_enabled = var.host_encryption_enabled`, default `true`, asserted by the aks test. checkov doesn't follow values through the object-typed variables |
| CKV_AZURE_115 private cluster, CKV_AZURE_170 paid SKU, CKV_AZURE_189 KV public access, CKV_AZURE_139 ACR public access, CKV_AZURE_233 ACR zone redundancy | **Met in prod, deliberately not in dev** (cost: Free tier, Standard ACR without private endpoints, operator-IP allow-list). The prod and dev tests pin each. The same weakness shows in the other direction: checkov produced **identical results for dev and prod**, and in one run *passed* CKV_AZURE_115 for dev, which is public. It can't see per-env values here, so the env tests are the source of truth |
| CKV_AZURE_117 disk encryption set (CMK) | **Not done.** OS disks are ephemeral (on the host-encrypted temp disk), and the service has no persistent volumes. CMK needs a Key Vault key plus a disk encryption set; see Limits |
| CKV_AZURE_164 ACR trusted images | **Not applicable.** `trust_policy_enabled` (Docker Content Trust) was removed in azurerm 5.0 because the service retired it. Signing is cosign plus admission policy; see supply-chain-guard |
| CKV_AZURE_163 / 166 image scanning, quarantine | **Out of scope.** Scanning is Defender for Containers (a subscription-level plan) and Trivy in CI; quarantine needs a scanner integration |
| CKV_AZURE_165 geo-replication | **Out of scope.** Single region |
| Parsing error in `modules/observability/prometheus_rules.tf` | **checkov limitation.** Its HCL parser can't handle an attribute named `for`, which `azurerm_monitor_alert_prometheus_rule_group` requires. The resource is in its own file so only it is unscanned. Terraform and the tests parse it fine |

**Manifests:** `scripts/check-manifests.sh` → `Summary: 8 resources found in 8 files - Valid: 8, Invalid: 0, Errors: 0, Skipped: 0`. kubeconform is strict, against Kubernetes 1.34. The SecretProviderClass and the Azure ServiceMonitor are checked against CRDs-catalog schemas.

**Workflow:** `actionlint` reports nothing on `ci.yml`. Every action is pinned to a commit SHA, and downloaded binaries are checked against their published SHA-256.

## Kubernetes side: reading a Key Vault secret with no secret in Git

```text
k8s/serviceaccount.yaml        annotation azure.workload.identity/client-id: <id-slo-service client ID>
k8s/deployment.yaml            label azure.workload.identity/use: "true", serviceAccountName: slo-service,
                               CSI volume → secretProviderClass slo-service-kv, mounted read-only at /mnt/secrets
k8s/secretproviderclass.yaml   provider azure, clientID + keyvaultName + tenantId, object orders-db-password
```

The values substituted in (`scripts/render-k8s.sh` reads them from `terraform output`) are a client ID, a tenant ID and a vault name. None are secrets. They are useless without a token that only a pod running as `slo/slo-service` in this cluster can obtain. The secret value itself is set out of band (`az keyvault secret set`), so it is never in Git or in Terraform state. `secretObjects` is deliberately unset, so the value isn't copied into a Kubernetes Secret in etcd either.

The pod spec is the hardened one from k8s-slo-service's chart (non-root, read-only root fs, all capabilities dropped, seccomp). It passes Pod Security *restricted*, which the namespace also enforces with Pod Security Admission. The NetworkPolicy allows only DNS egress. The Key Vault call comes from the CSI driver on the node, not from the pod.

## Apply it

Not done yet. This is the intended path once there is a subscription.

```bash
az login                                         # an account with Owner (or Contributor + User Access Administrator)
az account set --subscription <id>
export TF_VAR_subscription_id=$(az account show --query id -o tsv)

# one-time, per subscription
az feature register --namespace Microsoft.Compute --name EncryptionAtHost   # for host_encryption_enabled
az provider register -n Microsoft.Compute

# state backend (not managed here): see envs/dev/backend.hcl.example for the az commands
cp envs/dev/backend.hcl.example envs/dev/backend.hcl   # fill in the storage account

cd envs/dev
terraform init -backend-config=backend.hcl
terraform plan -out tfplan -var 'operator_ip_ranges=["<your IP>/32"]' -var 'admin_member_object_ids=["<your Entra object ID>"]'
terraform apply tfplan

# secret value set by a human, never by Terraform
az keyvault secret set --vault-name "$(terraform output -json workload_identity | jq -r .key_vault_name)" \
  --name orders-db-password --value "<value>"

# image into ACR, then deploy (kubelogin handles the Entra login since local accounts are off)
az acr build -r "$(terraform output -raw acr_login_server | cut -d. -f1)" -t slo-service:0.1.0 ../../../k8s-slo-service
az aks get-credentials -g "$(terraform output -raw resource_group_name)" -n "$(terraform output -raw cluster_name)"
kubelogin convert-kubeconfig -l azurecli
bash ../../scripts/render-k8s.sh dev 0.1.0 | kubectl apply -f -
```

The Terraform identity needs Microsoft Graph permission to create groups (`Group.ReadWrite.All`, or the Groups Administrator role) for the azuread resources. Prod is the same with `envs/prod`. Its API server is private, so `kubectl` needs a VPN, a Bastion or a runner inside the VNet. Terraform itself only talks to Azure Resource Manager, so applying prod works from outside.

Run the checks:

```bash
for d in modules/* envs/dev envs/prod; do terraform -chdir=$d init -backend=false && terraform -chdir=$d test; done
bash scripts/tests-can-fail.sh
python -m venv .venv && .venv/Scripts/pip install checkov==3.4.6 && .venv/Scripts/checkov -d envs/prod --framework terraform
```

## Limits

- **Never applied to a real subscription.** Everything above runs against mocked providers. `terraform validate` checks the configuration against the provider schema. The tests check what Terraform *would send*. Neither checks what Azure *accepts*. Things only an apply can reveal:
  - region or SKU availability (D*ds_v5 in all three zones of Southeast Asia, Managed Grafana 12 in the region);
  - quota;
  - AKS rejecting a combination, e.g. ephemeral OS disk sizes against the VM's temp disk (64 GiB on D2ds_v5's 75 GiB, 128 GiB on D4ds_v5's 150 GiB);
  - whether role assignments propagate before the cluster create needs them (the `depends_on` is there; Entra replication lag is the usual failure);
  - the Azure Policy add-on syncing the assignments (it takes up to ~20 minutes).
- **Mocks can only check what the code says.** A wrong but self-consistent assumption passes. Examples: the `rsName: ama-metrics` pod label the NetworkPolicy uses to let the managed Prometheus scraper in, the Container Insights DCR stream names, and the `configurationAccessEndpoint` association. Each is taken from Microsoft's docs or examples and not verified against a running cluster.
- **checkov is a weak signal here.** As shown above, it can't resolve values passed through the env roots' object variables, so its results are the same for dev and prod. A `terraform plan -out` + `checkov -f plan.json` per env would fix that, but it needs credentials.
- **Not covered:**
  - customer-managed keys (etcd KMS, disk encryption set);
  - Defender for Containers (a toggle, off by default for cost);
  - ingress or a WAF (the service is ClusterIP only);
  - egress filtering (Azure Firewall; NSGs here are inbound only);
  - multi-region and ACR geo-replication;
  - backup (Velero or AKS Backup);
  - image signature verification at admission. Azure Policy's image-integrity initiative exists, but supply-chain-guard's Kyverno policies already do this and could be layered on.
- **Entra groups are created by Terraform.** That needs Graph permissions many organisations won't give a pipeline. In those, pass existing group object IDs instead (a small change to `modules/platform`).
- **The service doesn't read the secret yet.** k8s-slo-service has no database. The mounted `orders-db-password` file proves the identity path (pod → federated token → Key Vault), not an app feature.
- **The Grafana dashboard isn't imported by Terraform.** `az grafana dashboard import --definition ../k8s-slo-service/chart/files/dashboard.json` should work, but the datasource UID will likely need remapping to the managed Prometheus datasource.
- **Cost figures are list-price estimates** with assumed ingestion volumes. See `docs/cost.md`: ≈ $349/month dev, ≈ $1,684/month prod at minimum scale (prices retrieved 2026-11-19).
