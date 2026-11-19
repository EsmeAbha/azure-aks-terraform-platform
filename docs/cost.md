# Estimated monthly cost

**Prices retrieved 2026-11-19**, USD, pay-as-you-go, region **Southeast Asia** (`southeastasia`),
730 hours and 30.4 days per month. Source: the [Azure Retail Prices API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices)
(`https://prices.azure.com/api/retail/prices`), which is the data behind the pricing pages for
[AKS](https://azure.microsoft.com/pricing/details/kubernetes-service/),
[Linux VMs](https://azure.microsoft.com/pricing/details/virtual-machines/linux/),
[Container Registry](https://azure.microsoft.com/pricing/details/container-registry/),
[Azure Monitor](https://azure.microsoft.com/pricing/details/monitor/),
[Managed Grafana](https://azure.microsoft.com/pricing/details/managed-grafana/),
[Load Balancer](https://azure.microsoft.com/pricing/details/load-balancer/),
[NAT Gateway](https://azure.microsoft.com/pricing/details/azure-nat-gateway/) and
[Private Link](https://azure.microsoft.com/pricing/details/private-link/).
Nothing here was billed: the stack has never been applied. Treat these as order-of-magnitude
numbers for choosing between options, not a quote.

## Unit prices used

| Meter | Price |
|---|---|
| AKS Standard tier ("Standard Uptime SLA") | $0.10 / cluster-hour |
| D2ds v5, Linux | $0.141 / hour |
| D4ds v5, Linux | $0.282 / hour |
| ACR Standard / Premium registry unit | $0.6666 / $1.6666 per day |
| Standard Load Balancer (first 5 rules) | $0.025 / hour |
| Standard static public IPv4 | $0.005 / hour |
| NAT gateway | $0.045 / hour + $0.045 / GB processed |
| Private endpoint | $0.01 / hour |
| Log Analytics, Analytics Logs ingestion | $2.99 / GB (31 days retention included), then $0.13 / GB-month |
| Managed Prometheus metrics ingestion | $0.16 / 10M samples |
| Managed Grafana Standard | $0.0445 / hour per instance + $6 / active user-month; zone redundancy $0.0534 / hour |

## dev (≈ $349 / month)

| Item | Monthly |
|---|---|
| AKS control plane, Free tier | $0.00 (see note 1) |
| Nodes: 2 × D2ds_v5 (minimum of the system and user pools; ephemeral OS disks, so no disk charge) | $205.86 |
| Standard Load Balancer for outbound | $18.25 |
| Outbound public IP | $3.65 |
| ACR Standard | $20.26 |
| Key Vault private endpoint | $7.30 |
| Log Analytics, assuming ~0.3 GB/day (hard cap 1 GB/day = at most ~$91) | $27.27 |
| Managed Prometheus, assuming ~20k active series scraped every 30 s | $28.02 |
| Managed Grafana Standard, 1 user | $38.48 |
| **Total** | **≈ $349** |

## prod (≈ $1,684 / month at minimum scale)

| Item | Monthly |
|---|---|
| AKS control plane, Standard tier (SLA) | $73.00 |
| Nodes: 6 × D4ds_v5 (3 system + 3 user, one per zone) | $1,235.16 |
| Managed NAT gateway + public IP + ~50 GB egress processed | $38.75 |
| ACR Premium | $50.66 |
| Private endpoints (ACR, Key Vault) | $14.60 |
| Log Analytics, ~1 GB/day, 90-day retention (cap 5 GB/day) | $98.80 |
| Managed Prometheus, ~60k active series at 30 s | $84.05 |
| Managed Grafana Standard + zone redundancy, 3 users | $89.47 |
| **Total** | **≈ $1,684** |

Nodes are ~73% of prod. At the autoscaler maximums (5 system + 9 user) node cost is ≈ $2,882.
The obvious levers, none applied here: a 1- or 3-year savings plan or reservation on the node
VMs, a Spot user pool for dev, and a smaller system pool size in prod once real usage is known.

## Notes and assumptions

1. **A new AKS meter.** The API lists `FreeTierInfrastructureCost Uptime SLA` at $0.05/hour
   (≈ $36.50/month) with an effective date of 2026-10-01. Its name suggests a charge on
   Free-tier clusters, but I could not confirm from the pricing page what it applies to, so it is
   **not** in the dev total. If it does apply, dev is ≈ $386.
2. **Volumes are guesses.** Log and metric ingestion depend on traffic, log verbosity and how many
   series the default managed-Prometheus scrape config collects; the 20k/60k series and
   0.3/1 GB/day figures are assumptions, not measurements. The daily cap bounds the log bill.
3. **Not included:** internet egress (the service isn't exposed publicly), Key Vault operations
   (≈ $0.03 per 10k; a few cents at a 2-minute rotation poll), action-group notifications (first
   1,000 emails free), Microsoft Defender for Containers (off by default; billed per vCore if
   `defender_enabled = true`), and the Terraform state storage account.
4. Prices are list prices in USD; a real subscription may have different rates (EA/MCA discounts,
   credits) and currencies.
