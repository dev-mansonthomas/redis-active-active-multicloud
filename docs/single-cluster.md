# Deploy a Redis Enterprise cluster on ONE Kubernetes cluster

For humans. Agents: ADR [0015](adr/0015-single-cluster-selection.md), `CLAUDE.md`, `docs/specs/`.

The default of this rig is two clusters linked as an Active-Active pair. `--single` builds **one** GKE cluster with a
plain Redis Enterprise cluster (REC) and nothing else: a base for demos that bring their own database or data
pipeline (RDI, a SQL source, Redis Insight...). **GCP only** for now.

| You get | You do not get |
|---|---|
| 1 regional GKE cluster (3 zones, 1 node per zone), VPC, firewalls | the second cluster |
| HAProxy ingress (SNI passthrough), Redis Enterprise operator + admission webhook | RERC link (step 03) |
| 1 REC (`rec-a` for cluster 1, `rec-b` for cluster 2), reachable by name through a wildcard DNS record | an Active-Active database (step 04) |
| Cluster Manager session timeout raised to 24 h, admin login printed by `05-get-cluster-info.sh` | any database at all: you create yours |

Measured on GCP (2026-11-27): deploy ≈ 9 min, destroy ≈ 8 min.

## 1. Prerequisites

Same as the two-cluster deployment, for **one** region:

- Tools on the host: `bash` 5, `tofu`, `kubectl`, `helm`, `jq`, `curl`, `gcloud` + `gke-gcloud-auth-plugin` (README §1.1).
- A GCP project with billing and quota for 24 vCPU in the region (3 nodes of `n1-standard-8`).
- A **Cloud DNS managed zone** for your sub-domain, delegated at your registrar (README, GCP section).
- Logged in twice: `gcloud auth login` and `gcloud auth application-default login`.
- Once per project, by an IAM admin: `./gcp-setup.sh --dry-run`, then `./gcp-setup.sh` (node service account, deployer roles, APIs; [`gcp-iam.md`](gcp-iam.md)).

## 2. Configuration (`config.sh`)

```bash
cp config.example.sh config.sh        # personal values; config.sh is gitignored
$EDITOR config.sh
./scripts/verify-config.sh all        # config.sh satisfies every Terraform variable (no cloud needed)
```

Everything comes from `config.sh`. Set at least:

| Variable | Meaning | Example |
|---|---|---|
| `CLOUD_PROVIDER` | must be `gcp` | `gcp` |
| `GCP_PROJECT_ID` | project that hosts everything | `my-redis-project` |
| `GCP_ACCOUNT` | deploy identity (leave empty to auto-detect) | `deployer@my-redis-project.iam.gserviceaccount.com` |
| `GCP_NODE_SERVICE_ACCOUNT` | least-privilege node service account created by `gcp-setup.sh` | `gke-nodes@my-redis-project.iam.gserviceaccount.com` |
| `GCP_DNS_ZONE` | Cloud DNS zone you own | `gcp.example.com` |
| `CLUSTER_PREFIX` | prefix of every cloud resource; **unique per person** on a shared project; keep it short: GKE caps `<prefix>-<region>-nodes` at 40 chars (the preflight checks) | `redis-jdoe-aa` |
| `owner`, `skip_deletion` | mandatory labels (`firstname_lastname`, `yes`/`no`) | `jane_doe`, `yes` |
| `GCP_REGION1`, `GCP_ZONES1` | region and zones of **cluster 1** | `us-central1`, `us-central1-a,us-central1-b,us-central1-c` |
| `GCP_INSTANCE_TYPE` | machine type of the nodes | `n1-standard-8` |
| `NS` | Kubernetes namespace of the REC | `rec` |
| `RE_ALIAS1`, `RE_ALIAS2` | short public names: the REC is `rec-<alias>` | `a`, `b` |
| `RE_LICENSE_FILE1`, `RE_LICENSE_FILE2` | optional license file of cluster 1 / 2, **outside the repository**; empty = trial mode (30 days, 4 shards) | `~/licenses/demo.lic` |
| `RE_LICENSE_PUBKEY_FILE` | optional PEM public key: lets the deploy check expiry, signature and cluster name before spending anything | `~/licenses/license-public.pem` |

Notes:

- **The cluster-2 values stay required** (`GCP_REGION2`, `GCP_ZONES2`, `GCP_SUBNET_CIDR2`, `GCP_PODS_CIDR2`, `GCP_SERVICES_CIDR2`), even when you deploy only cluster 1: Terraform asks for every variable and `config.sh` is shared with the two-cluster mode. Leave the example values.
- With `--single 2`, the **cluster-2** values are the ones that are used (region, zones, CIDRs, `RE_ALIAS2`).
- Sizing of the REC: `RE_NODES` (3, one per zone), `RE_CPU` (`4000m`), `RE_MEMORY` (`16Gi`); nodes per zone `GCP_NODE_COUNT`, autoscaling `GCP_NODE_MIN_COUNT` / `GCP_NODE_MAX_COUNT`. The defaults use most of 3 × `n1-standard-8`: there is little room left for other workloads on the same nodes (`TODO.md` K5).
- `GCP_CLUSTER_TIMEOUT` (default `90m`): GKE operations can take long.
- Full list, with comments: `config.example.sh`.

## 3. Command line

```bash
./gcp-deploy.sh --single --plan-only    # review: preflight + tofu plan, changes nothing
./gcp-deploy.sh --single                # cluster 1 (the default)
./gcp-deploy.sh --single 2              # cluster 2 instead
./gcp-deploy.sh --destroy               # remove it: no flag needed
```

| Option | Effect |
|---|---|
| `--single [1\|2]` | Deploy only cluster 1 (default) or cluster 2. The number is optional and must directly follow the flag. No option at all = two clusters, as before. |
| `--plan-only` | Preflight + `tofu plan`, then stop. **Run it first.** |
| `--destroy` | Tear down whatever the Terraform state holds. `--single` is ignored here (with a warning): the state decides. |
| `--skip-preflight` | Skip the prerequisite checks (not recommended). |
| `-h`, `--help` | Usage. |

Exit codes: `0` ok · `1` failure · `2` bad usage or **refused selection** (see §5).

Optional environment variables (set them in front of the command):

| Variable | Default | Effect |
|---|---|---|
| `OPERATOR_VERSION` | `v8.2.0-13` | Redis Enterprise operator bundle |
| `HAPROXY_CHART_VERSION` | `0.16.1` | HAProxy ingress chart |
| `DNS_TTL` | `60` | TTL of the wildcard record |
| `RE_UI_SESSION_TIMEOUT_MINUTES` | `1440` | Cluster Manager session timeout |

`aws-deploy.sh` and `azure-deploy.sh` reject `--single` (exit 2).

## 4. What the run does

| Step | Single-cluster mode |
|---|---|
| Preflight | tools, both credentials, APIs, **the selected region only** (zones, machine type), Cloud DNS zone, name length and collisions, `config.sh` completeness, `tofu validate` |
| 01 OpenTofu | the shared VPC + 2 firewalls, **one** subnet, **one** cluster (the other is simply not created); loads the kubeconfig context named after the cluster |
| 02 / 02a | one cluster: ingress, operator, REC, admission webhook, wildcard DNS record `*.rec-a.<zone>`, session timeout; waits for the REC to be `Running` |
| 03 RERC, 04 database | **skipped** (they refuse to run on a single-cluster deployment) |
| 05 info | prints the REC login and hints; "Database: none (single-cluster deployment)" |

Logs: `debug/gcp-deploy-<ts>.log` (and one `debug/02a-setup-rec-a-<ts>.log`).

## 5. Guardrails

- **The OpenTofu state is the truth.** `--destroy` never needs the flag.
- **A selection that would delete a deployed cluster is refused** (exit 2): with cluster 2 deployed, `--single` (cluster 1) would destroy it. Run `--destroy` first. Running the plain command (both clusters) while one exists is allowed and adds the other cluster.
- Adding or removing one cluster of an existing deployment is not otherwise supported.
- `scripts/05-get-cluster-info.sh`, `providers/gcp/get-credentials.sh` and `scripts/get-logs.sh` follow the state too, so they never query a cluster that does not exist.

## 6. Result and access

```bash
./scripts/05-get-cluster-info.sh                 # login, hints
kubectl --context <cluster> -n rec get rec       # STATE = Running, NODES 3
./scripts/webui.sh 1                             # tunnel to the Cluster Manager UI: https://localhost:8443
```

The kubeconfig context is named exactly like the cloud cluster: `<CLUSTER_PREFIX>-<region>` (`CLUSTER1` or `CLUSTER2` in `config.sh`).

What a consumer needs to know:

| Fact | Value |
|---|---|
| Namespace | `$NS` (default `rec`) |
| REC name | `rec-a` (cluster 1) or `rec-b` (cluster 2): `rec-<RE_ALIAS>` |
| Admin login | secret `rec-a` in the namespace (`username`, `password`); printed by step 05 |
| REST API / UI host | `api.rec-a.<GCP_DNS_ZONE>` (through the ingress); the UI itself only through `webui.sh` |
| Database hosts | a database named `X` is published at `X-db.rec-a.<GCP_DNS_ZONE>:443`; the ingress routes by SNI, so clients must send the host name (`redis-cli --sni`) |
| In-cluster service | `rec-a.rec.svc.cluster.local` |
| License | 30-day trial, 4 shards, unless `RE_LICENSE_FILE1` / `RE_LICENSE_FILE2` name a license file (README §1.4b); the state is in `rec.license` of the JSON (§7) |

Create your database on this REC with a `RedisEnterpriseDatabase` in the same namespace; a minimal example is
`redis-enterprise-testing/standalone-db/yml/01-create-db.yml` (`kubectl apply -n rec -f …`). The operator in this
rig is namespace-scoped: databases in other namespaces are not wired (`TODO.md` K6). Database access settings
(TLS, client certificates, users) are yours to set; [ADR 0011](adr/0011-database-client-access-model.md) records what the
Active-Active database needed and why.

## 7. For programs: `scripts/cluster-info-json.sh`

A project that builds on this cluster (the RDI project: it starts the cluster with `--single`, then deploys PostgreSQL,
RDI, Redis Insight...) must not scrape the output of step 05. It calls:

```bash
./scripts/cluster-info-json.sh                       # JSON on stdout, clusters of the Terraform state
./scripts/cluster-info-json.sh --no-secrets          # no password in the output
./scripts/cluster-info-json.sh --cluster 2           # only cluster 2
./scripts/cluster-info-json.sh --output info.json    # file, mode 600, nothing on stdout
./scripts/cluster-info-json.sh --compact             # one line
```

| Rule | Detail |
|---|---|
| stdout | **only** the JSON; diagnostics go to stderr |
| Exit code | `0` every listed cluster answers · `1` at least one does not (the JSON is still printed, `reachable` says which) · `2` bad usage |
| Secrets | the admin password is included **by default** (`secretsIncluded: true`). `--no-secrets` sets it to `null`. No log file is written, because the output holds a password. Do not commit the output. |
| Live vs configured | fields marked *live* come from `kubectl` and are `null` when the cluster is unreachable; the others come from `config.sh` and are always present |
| Where to run it | on the host that deployed (it reads the Terraform state of that checkout to know which clusters exist, and needs the cloud login). Elsewhere, pass `--cluster 1\|2`: without a readable state it assumes both clusters |
| Contract | `schemaVersion: 1`. New fields may be added at any time; renaming, removing or re-typing a field bumps `schemaVersion`. Consumers must check it. |

Shape (values are examples):

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-12-02T15:04:05Z",
  "cloud": "gcp",
  "mode": "single",
  "project": "my-redis-project",
  "dnsZone": "gcp.example.com",
  "namespace": "rec",
  "owner": "jane_doe",
  "secretsIncluded": true,
  "clusters": [
    {
      "index": 1,
      "name": "redis-jdoe-aa-us-central1",
      "region": "us-central1",
      "zones": ["us-central1-a", "us-central1-b", "us-central1-c"],
      "kubeContext": "redis-jdoe-aa-us-central1",
      "reachable": true,
      "getCredentialsCommand": "gcloud container clusters get-credentials redis-jdoe-aa-us-central1 --region us-central1 --project my-redis-project",
      "kubeApiServer": "https://34.9.9.9",
      "rec": {
        "name": "rec-a",
        "namespace": "rec",
        "state": "Running",
        "nodes": 3,
        "version": "8.2.0-46.13",
        "licenseExpiration": "2026-12-27T17:28:09Z",
        "internalFqdn": "rec-a.rec.svc.cluster.local",
        "apiHost": "api.rec-a.gcp.example.com",
        "apiUrl": "https://api.rec-a.gcp.example.com",
        "dbFqdnSuffix": "-db.rec-a.gcp.example.com",
        "uiService": "rec-a-ui",
        "uiPort": 8443,
        "adminSecret": "rec-a",
        "adminUsername": "demo@example.com",
        "adminPassword": "…",
        "databaseHosts": [],
        "license": {
          "source": "cluster", "reachable": true, "installed": true, "configured": false,
          "mode": "trial", "valid": true, "expired": false,
          "activationDate": "2026-12-01T00:00:00Z", "expirationDate": "2026-12-31T00:00:00Z", "daysLeft": 28,
          "shardsLimit": 4, "ramShardsLimit": 4, "flashShardsLimit": 0,
          "ramShardsInUse": 0, "flashShardsInUse": 0,
          "features": ["bigstore"], "owner": "Redis", "clusterName": "rec-a.rec.svc.cluster.local"
        }
      },
      "ingress": {
        "class": "haproxy", "namespace": "ingress-controller", "service": "haproxy-ingress",
        "address": "34.1.2.3", "wildcardRecord": "*.rec-a.gcp.example.com"
      },
      "capacity": {
        "machineType": "n1-standard-8", "k8sNodes": 3,
        "recNodes": 3, "cpuPerRecNode": "4000m", "memoryPerRecNode": "16Gi"
      }
    }
  ],
  "activeActiveDatabase": null
}
```

| Field | Origin | Use |
|---|---|---|
| `mode` | state | `single` or `active-active` |
| `clusters[].kubeContext` | config | `kubectl --context <it> -n <namespace> …`; load it first with `getCredentialsCommand` if absent from the kubeconfig |
| `clusters[].kubeApiServer` | kubeconfig (live) | the Kubernetes API endpoint of that context |
| `rec.state`, `nodes`, `version`, `licenseExpiration` | `kubectl get rec` (live) | wait for `state == "Running"` before deploying anything |
| `rec.apiUrl`, `adminUsername`, `adminPassword` | config + secret `rec-a` (live) | Redis Enterprise REST API through the ingress (`https://…/v1/…`, basic auth); the certificate is the cluster's own |
| `rec.internalFqdn`, `uiService`, `uiPort` | config | in-cluster access (`https://rec-a.rec.svc.cluster.local:9443` for the API; `svc/rec-a-ui:8443` for the UI) |
| `rec.dbFqdnSuffix` | config | public host of a database `X` is `X` + this suffix, port 443, **SNI required** |
| `rec.databaseHosts` | ingress (live) | the database hosts already published |
| `rec.license` | cluster REST `GET /v1/license`, whitelisted (live) | `mode` (`trial` · `licensed` · `licensed-outside-rig`), `valid`, dates, `daysLeft`, shard limits (RAM, flash, total) and in use. **Never the license text.** `{"reachable": false}` when the cluster does not answer. How many shards you can create: `ramShardsLimit - ramShardsInUse`. |
| `ingress.address` | service `haproxy-ingress` (live) | public address of the load balancer |
| `capacity` | config + nodes (live) | what the REC reserves (`recNodes` × `cpuPerRecNode` / `memoryPerRecNode`) on `k8sNodes` nodes of `machineType`: what is left for PostgreSQL, RDI, Insight |
| `activeActiveDatabase` | state | `null` in single mode; in `active-active` mode: `name`, `port`, `username` (`default`), `password`, `hosts` |

Examples for a consumer:

```bash
info=$(./scripts/cluster-info-json.sh) || echo "a cluster does not answer" >&2
[ "$(jq .schemaVersion <<<"$info")" = 1 ] || { echo "unknown schema" >&2; exit 1; }
ctx=$(jq -r '.clusters[0].kubeContext' <<<"$info")
jq -r '.clusters[0].getCredentialsCommand' <<<"$info"     # run it if the context is missing
kubectl --context "$ctx" -n "$(jq -r .namespace <<<"$info")" get rec "$(jq -r '.clusters[0].rec.name' <<<"$info")"
curl -sk -u "$(jq -r '.clusters[0].rec.adminUsername' <<<"$info"):$(jq -r '.clusters[0].rec.adminPassword' <<<"$info")" \
     "$(jq -r '.clusters[0].rec.apiUrl' <<<"$info")/v1/cluster" | jq .name
```

Tests: `tests/shell/test_cluster_json.sh` (stubbed `kubectl`/`tofu`): schema, `--no-secrets`, cluster selection, unreachable cluster, file mode, no password in `debug/`.

## 8. Limits

- GCP only; the other clouds always create two clusters (`TODO.md` K1).
- `scripts/chaos.sh` needs both clusters and exits 2 on a single-cluster deployment; the chaos console only shows the missing cluster as unreachable.
- The cluster list of `cluster-info-json.sh` comes from the Terraform state of the checkout that deployed it (see §7): run it there, or pass `--cluster`.
- The name-collision preflight is skipped when the Terraform state is not empty.

## 9. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Cluster 2 (...) is already deployed and is not in this selection` | a two-cluster deployment exists | `./gcp-deploy.sh --destroy`, then `--single`; or run the plain command to keep both |
| `--single is only supported on gcp` | you ran `aws-deploy.sh` / `azure-deploy.sh` | use `gcp-deploy.sh` |
| `unknown option: 3` | `--single 3` | the number is 1 or 2 |
| `FATAL: bash 5+ is required` | macOS bash 3.2 first in `PATH` | `brew install bash`, Homebrew's `bin` first in `PATH` |
| `no Cloud DNS managed zone for …` | wrong `GCP_DNS_ZONE` or project | the preflight lists the zones that exist |
| `secret 'rec-b' not found` when running step 05 yourself | you deployed cluster 1 and the script looks at cluster 2 | update to a version with `re_resolve_clusters`; it follows the state |
| REC stays in `Pending` / `Error` | quota, node capacity or a slow image pull | `./scripts/get-logs.sh`, then `kubectl --context <cluster> -n rec describe rec rec-a` |
| `kubectl`/`k9s` hangs on a dead cluster after a destroy | stale kubeconfig context | `--destroy` now removes them; otherwise `kubectl config delete-context <cluster>` |
