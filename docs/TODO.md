# TODO

Compiled **2026-09-04** from: the actual code, `shellcheck`/`ruff`/`tofu validate` output, the
root-level AI-generated status docs (`MULTI_CLOUD_COMPLETE.md`, `PHASE*_COMPLETE.md`,
`VALIDATION_CHECKLIST.md`, `EFFORT_ESTIMATION.md`), `README.md`'s own Todo list, and git history.

There are **no `TODO`/`FIXME`/`HACK` comments in the code** — every item below was derived from
observed behaviour or a doc/code conflict.

**Severity:** 🔴 blocker · 🟠 high · 🟡 medium · 🔵 low/hygiene

---

## A. Multi-cloud completion — the headline gap

`MULTI_CLOUD_COMPLETE.md` claims all three phases are complete and "production-ready".
`VALIDATION_CHECKLIST.md` has **183 unchecked boxes and 0 checked**. Nothing was executed.

| | Item | Sev | Notes |
|---|---|---|---|
| A1 | ✅ **DONE** — step 02 rewritten provider-agnostic: **0 direct cloud calls**. Credentials via `re_kube_credentials` → `providers/$CLOUD_PROVIDER/get-credentials.sh`; DNS via `re_dns_lib` + `re_dns_upsert` → `common/dns-$CLOUD_PROVIDER.sh`. Also added: `helm upgrade --install` (idempotent), pinned chart/operator versions, REC-Running wait, and a post-deploy DNS resolution check. | ✅ |
| A2 | ✅ **DONE** — steps 02–05 now source `common/lib.sh`, use `$REPO_ROOT`/`$TEMPLATES_DIR`/`$YAML_DIR`, and the `cat config.sh` lines are gone. Verified by running each script from the repo root, from `scripts/`, and from `/tmp` — identical startup. Also rewrote `providers/*/get-credentials.sh` (they hardcoded the `redis-` prefix and sourced `../../config.sh` relatively). | ✅ |
| A3 | ✅ **DONE** — solved structurally, not by patching two lines. `common/lib.sh::re_export_tf_vars` exports **every** `TF_VAR_*` from `config.sh` for all three clouds; used by step 01 and teardown. `scripts/verify-config.sh` proves it credential-free. | ✅ |
| A4 | ✅ **DONE** — `required_providers` pinned at `azurerm ~> 5.4` and `node_provisioning_profile { mode = "Manual" }` added to both clusters. `tofu validate` passes. | ✅ | Azure is now **last** priority (no access). Note azurerm **5.4.0 is the latest release**, so "update to latest" means fixing the code *forward*, **not** pinning back to `~> 4.26`. See §G. |
| A5 | ✅ **DONE** — all `variables.tf` now have **0 defaults** (azure 13, aws 13, gcp 22 variables as of 2026-11-27) and every value comes from `config.sh`. Also found and fixed: AWS declared 5 variables it never used (`eks_version`, `node_instance_type`, `node_desired/min/max_size`) while hardcoding 1.29 / t3.xlarge. | ✅ |
| A6 | **Partially done (2026-11-25).** `scripts/chaos.sh` is now provider-dispatched and CWD-independent: **Azure** (verbatim commands, behaviour unchanged) and **GCP** (`gcloud compute instances reset`; region outage = node pool autoscaling off + resize to 0, restored afterwards). **Untested on both** — no Azure access, GCP not yet run. AWS is not supported. `providers/*/chaos-provider.sh` are still dead code: delete or fold in. | 🟠 | Needs one real chaos run on GCP, and one on Azure when access returns. |
| A7 | ✅ **DONE** — teardown now sources `common/dns-aws.sh` / `common/dns-gcp.sh` and calls `delete_dns_record` per cluster. Those files were dead code since Phase 2/3. | ✅ |
| A8 | **Partially done.** `re_ingress_address` now returns `.ip` *or* `.hostname`, so step 02's wait works on EKS. **Still missing:** `common/dns-aws.sh` only creates A records, so a hostname needs CNAME/alias support — `re_dns_upsert` now **fails loudly** on AWS instead of writing a broken record. | 🟠 | Milestone 3 (AWS). |
| A9 | Remove `TF_VAR_aws_account_id` (declared by no AWS variable) or declare it. | 🔵 | Silently ignored. |
| A10 | **Actually run and tick `VALIDATION_CHECKLIST.md`** — one full create → chaos → destroy cycle per cloud. | 🔴 | The only way any completion claim becomes true. |
| A11 | Extract `common/dns-azure.sh` so all three clouds share one DNS interface. | 🟡 | Azure logic is inline in step 02. |
| A12 | **Cross-cloud Active-Active** (AKS ↔ EKS) — **nice-to-have, not a goal.** Two regions within one cloud is the demo. | 🔵 | Would need per-cluster provider selection; one `CLOUD_PROVIDER` per run makes it impossible today. Deferred, see ADR 0002 / 0010. |

## B. Security

| | Item | Sev | Notes |
|---|---|---|---|
| B1 | **Harden — do not close — public reachability.** The GCP firewall `redis-allow-redis-ports` opens TCP **8001, 8443, 9443, 10000-19999** (the Redis Enterprise **database endpoint** range) to `0.0.0.0/0`. Reaching the DB / management UI / status console **from anywhere is a stated product requirement**, so the fix is *authenticated + encrypted* exposure, not a closed port. | 🟠 | Do: enforce TLS on the DB endpoint, a strong generated DB password (not just the default admin), Redis ACLs, and drop `8001`/`9443` (internal operator/UI ports) from the public rule. Keep 443 + the DB port range reachable. **Do not** scope to a fixed client IP — that breaks the demo. |
| B2 | **Turn off `app.run(debug=True)`** in `flask/app.py`. | 🟠 | Werkzeug debugger = RCE on any exception. Gate behind `FLASK_DEBUG`. |
| B3 | Validate `<region>` in the Flask routes before interpolating it into a hostname. | 🟠 | Unvalidated user input; restrict to configured cluster names. |
| B4 | **REVERSED 2026-09-07 on the owner's call.** Passwords are now printed **by default** by step 05 (`--hide-secrets` opts out). This is a disposable demo rig whose purpose is to hand an operator something to paste into a UI — masking meant re-running with a flag every single time. Step 03 still passes the password via `curl -u` (visible in the process table); accepted for the same reason. Consistent with ADR 0010. | ✅ |
| B5 | ✅ **DONE** — pinned to `v8.2.0-13` (overridable via `OPERATOR_VERSION`). | ✅ |
| B6 | ✅ **DONE 2026-11-27** — `config.sh` untracked (`git rm --cached`) and gitignored; only `config.example.sh` is tracked. Its history (7 versions: domain names, `owner`, no credential) was not rewritten. | ✅ | Purging history would need `git filter-repo` + a force push; judged not worth it. |
| B7 | ~~Private clusters~~ — **rejected**: a private GKE/EKS control plane would break "1 command from anywhere". Instead keep public API-server endpoints and rely on cloud IAM + short-lived demo lifetime. | 🔵 | Deliberate trade-off, recorded in ADR 0010. Revisit only if a customer demands it. |
| B8 | Replace `curl -k` in step 03 with proper CA trust. | 🔵 | Self-signed operator certs; acceptable for a demo. |
| B9 | **Evaluate GCP resource-manager tags** for `owner`/`skip_deletion` on network resources. | 🟡 | Labels are impossible on `google_compute_{network,subnetwork,firewall}` and `google_container_node_pool` (verified against provider 8.1). Attribution there rests entirely on `CLUSTER_PREFIX` naming — a label-keyed reaper is blind to them. GCP *tags* (distinct from labels) may cover networks. See ADR 0006. |

## C. Correctness & robustness

| | Item | Sev | Notes |
|---|---|---|---|
| C1 | ✅ **DONE** — `re_yaml_dir_init [--clean]` in `common/lib.sh`; `rm -f`, `mkdir -p`. |  ✅ |
| C2 | ✅ **DONE** — `re_ns_ensure <context> <ns>` uses `--dry-run=client -o yaml \| kubectl apply -f -`. | ✅ |
| C3 | ✅ **DONE** — steps 04 and 05 use `$NS`; no literal `rec` remains. | ✅ |
| C4 | ✅ **DONE** — step 03 uses `kubectl -o jsonpath` directly instead of `jq` (no quoting ambiguity at all). | ✅ |
| C5 | **Mostly done** — every pipeline script now uses `set -uo pipefail` with explicit `\|\| re_die` at each failure point (deliberately not `-e`, so teardown and diagnostics can continue past a single failure). Remaining: `chaos.sh` and the `redis-enterprise-testing/` scripts. | 🔵 |
| C6 | ✅ **DONE** — step 04 now polls `reaadb .status.status` until `active` (10 min cap); step 05 warns instead of printing garbage when a host is missing. | ✅ |
| C7 | ✅ **DONE** — `return 1 2>/dev/null \|\| exit 1`. | ✅ |
| C8 | Retry with backoff in `continuous_load/load_generator.py` instead of `sys.exit(1)`. | 🟠 | The tool meant to **prove** continuity dies at the first chaos-induced blip. |
| C9 | Use `total_seconds()` in `redis_connectivity_benchmark.py`. | 🟡 | `.microseconds` **wraps at 1 s**, silently under-reporting slow calls. |
| C10 | ✅ **DONE** — ingress address wait raised to 36 × 10 s (6 min), REC-Running to 60 × 10 s (10 min), secrets/CRD to 24 × 5 s. | ✅ |
| C11 | Replace `az vmss list -o table \| grep` with `--query` in `chaos.sh`. | 🟡 | Brittle table parsing; always targets instance `[0]`. |
| C12 | **Partially done** — step 02 ends with a `dig` check on `api.<cluster>.<zone>` and warns if unresolved. A hard blocking wait is still not implemented. | 🔵 |
| C13 | Use delimited template tokens (`{{CLUSTER}}`). | 🔵 | Bare `s/CLUSTER/…/g` is a latent collision trap (ADR 0003). |
| C14 | Validate derived cluster names against `^[a-z]([a-z0-9-]*[a-z0-9])?$`. | 🔵 | A region with illegal characters yields an invalid resource name. |
| C15 | Guard `CLUSTER3` in `redis_connectivity_benchmark.py` as `launch_test.sh` does. | 🔵 | Reads it unguarded; would target a non-existent host. |

## D. Testing & CI — currently zero

| | Item | Sev | Notes |
|---|---|---|---|
| D1 | **Add CI** running `shellcheck`, `ruff`, `tofu fmt -check`, `tofu validate`. | 🟠 | 53 shell scripts, no `.github/`, no tests. This is the root cause of section A: three "COMPLETE" phases shipped unexecuted. |
| D2 | Add a `tofu validate` pre-commit hook. | 🟠 | Would have caught A4 (the Azure regression) immediately. |
| D3 | Make `launch_test.sh` **assert** the converged counter (expect 2000) and exit non-zero on mismatch. | 🟠 | **Next after this milestone.** Today it prints a number and a human decides. This is the project's core claim — it should be machine-checked. |
| D4 | Add an automated assertion to `chaos.sh`: zero writes lost across an outage. | 🟠 | `README.md`'s own Todo: *"chaos.sh: automate every action for HA testing"*. |
| D5 | A non-interactive `--yes` mode for `chaos.sh`. | 🟡 | `read -rp` blocks forever unattended. |
| D6 | Smoke-test the Flask console (a region down must render "unavailable", not 500). | 🟡 | That behaviour **is** the demo. |

## E. Repository hygiene

| | Item | Sev | Notes |
|---|---|---|---|
| E1 | **Delete the 8 legacy root duplicates** (`01`–`05`, `chaos.sh`, `recreate.sh`) + root `main.tf`/`variables.tf`/`output.tf` + `scripts/check-tags.sh`; add root wrappers instead. | 🟠 | **Only after A4** — the legacy root Terraform is currently the only Azure config that validates. See ADR 0009. |
| E2 | **Consolidate the 11 root `*.md` files.** `MULTI_CLOUD_COMPLETE.md`, `PHASE{1,2,3}_COMPLETE.md`, `IMPLEMENTATION_SUMMARY.md`, `MULTI_CLOUD_SUPPORT_PLAN.md`, `EFFORT_ESTIMATION.md`, `README_MULTI_CLOUD.md`, `QUICK_START_GUIDE.md`, `GIT_WORKFLOW.md` (~3,700 lines) are superseded by `docs/`. | 🟠 | They assert a completion that does not exist — actively misleading. Archive under `docs/archive/` or delete; keep `VALIDATION_CHECKLIST.md` (still useful) and `README.md`. |
| E3 | Fix `README.md`: it documents the **legacy** path and references `cli-cluster{1,2}.sh`, which do not exist (they are `aadb-cli-cluster{1,2}.sh`). | 🟠 | Documented instructions disagree with the intended architecture. |
| E4 | Sync `config.sh` with `config.example.sh`. | 🟡 | The example is **ahead**: `CLUSTER_RESOURCE_GROUP`, `DNS_RESOURCE_GROUP`, `GCP_CLUSTER_RESOURCE_GROUP`, `NODE_COUNT` are missing from `config.sh`. |
| E5 | Set `DNS_RESOURCE_GROUP` in the `aws`/`gcp` arms of `config.sh`, or make DNS scope provider-specific. | 🟡 | Unset for non-Azure; teardown passes an empty `-g`. |
| E6 | Clear the 82 `shellcheck` warnings. | 🟡 | 36 × SC2155, 26 × SC2034, 9 × SC2154, 5 × SC2148, 4 × SC2164, 2 × SC2207. Worst: `config.example.sh` (17), `common/dns-aws.sh` (11), `config.sh` (8), `common/dns-gcp.sh` (8). |
| E7 | Clear the 21 `ruff` findings (9 auto-fixable). | 🔵 | Incl. `DTZ005` naive `datetime.now()`. |
| E8 | Add shebangs to `config.sh`, `config.example.sh`, `continuous_load/{build-docker,deploy_container_on_k8s,remove_pod}.sh`. | 🔵 | SC2148 — the only `shellcheck -S error` findings. |
| E9 | Add `flask/requirements.txt`. | 🟡 | `flask`, `redis`, `kubernetes` are undeclared. |
| E10 | De-duplicate `get_config_var` (defined in both `flask/app.py` and `flask/k8s.py`). | 🔵 | Will drift. |
| E11 | Pin the load-gen image; drop `:latest`. | 🔵 | `thomasmanson458/redis-loadgen:latest`. |
| E12 | ~~Remove tracked `.DS_Store` files~~ — **not an issue**: present on disk but correctly gitignored and untracked. | 🔵 | Verified: `git ls-files` matches none. |
| E13 | ✅ **DONE** — renamed to `check-redis-enterprise.sh` and ported to `common/lib.sh`: output goes to `debug/re-state-<ts>/` instead of `logs/`, and it no longer starts with `rm -f ../logs/*.*`. It never had a cloud-specific call despite the name. | ✅ |
| E14 | Merge or close branch `aws_gcp_support`. | 🟡 | 5 unmerged commits; `MULTI_CLOUD_COMPLETE.md` calls it "ready to merge". It is **not** ready — see section A. |
| E15 | Bump the AWS/GCP provider pins and `eks_version = "1.29"`. | 🟡 | aws/google pinned `~> 5.0` (resolved 5.100.0 / 5.45.2), behind current majors. **Confirm versions via Context7 first.** |

## F. Feature backlog (from `README.md` and the plan docs)

| | Item | Sev |
|---|---|---|
| F1 | JSON & Search on the Active-Active DB | 🔵 |
| F2 | Rack-zone awareness | 🔵 |
| F3 | Auto Tiering / Flash | 🔵 |
| F4 | 3-way Active-Active (`CLUSTER3` — already read by the test tooling, ignored by the pipeline) | 🔵 |
| F5 | Remote Terraform state, if the rig ever needs >1 operator (ADR 0007) | 🔵 |

---

## G. Version upgrades — ✅ DONE (2026-09-04)

All components moved to their latest available versions. **All four OpenTofu configurations
validate.** Versions confirmed from the GitHub release APIs, PyPI, Docker Hub, the Helm chart
index, the AWS EKS docs and the Redis documentation.

| | Component | Was | Now | Verified |
|---|---|---|---|---|
| G1 | `google` provider | `~> 5.0` → 5.45.2 | **`~> 8.1` → 8.1.0** | `tofu validate` ✅ (clean, no HCL changes needed across 3 majors) |
| G2 | `aws` provider | `~> 5.0` → 5.100.0 | **`~> 6.63` → 6.63.0** | `tofu validate` ✅ |
| G3 | `azurerm` provider | **unpinned** → 5.4.0, **invalid** | **`~> 5.4` → 5.4.0** + `node_provisioning_profile { mode = "Manual" }` on both clusters | `tofu validate` ✅ — was failing |
| G3b | root legacy `main.tf` | unpinned, lock at 4.26.0 | same pin + block; lock refreshed to 5.4.0 | `tofu validate` ✅ |
| G4 | Redis Enterprise operator | unpinned GitHub **`master`** | **`v8.2.0-13`** (2026-08-07) | bundle URL returns HTTP 200 |
| G5 | EKS `eks_version` | `1.29` (out of standard support) | **`1.36`** | newest in EKS standard support; operator 8.2.0 supports 1.33–1.36 |
| G5b | GKE version | `release_channel = "REGULAR"` | unchanged — a channel, not a pin; tracks recent versions automatically | — |
| G6 | `haproxy-ingress` chart | `0.14.4` | **`0.16.1`** | newest stable in the chart index (0.17.0 is alpha) |
| G7 | `memtier_benchmark` image | untagged (`latest`) | **`:2.5.1`** | tag exists on Docker Hub |
| G8 | Python deps | **entirely unpinned** | `redis==8.1.0`, `Flask==3.1.3`, `kubernetes==36.0.3`, `python-dotenv==1.2.3`, `requests==2.34.2`, `urllib3==2.7.0` | `pip install --dry-run` resolves ✅ |
| G8b | `flask/requirements.txt` | **did not exist** | created (Flask, redis, kubernetes) — closes E9 | `pip install --dry-run` resolves ✅ |
| G9 | Load-gen base image | `python:3.12-slim` | **`python:3.14-slim`** | matches the global Python default |

Both copies of `02-setup-haproxy.sh` (`scripts/` and the legacy root one) were updated, so the
currently-working Azure path is not left on old versions.

**Note:** `.terraform.lock.hcl` now exists for all three `providers/*` directories (new,
untracked) and the root lock moved 4.26.0 → 5.4.0. Committing these is what makes the versions
reproducible — see ADR 0007.

**Not done (unrelated hygiene, still open):** E6 (82 shellcheck warnings), E7 (21 ruff findings),
E8 (5 missing shebangs — the only `shellcheck -S error` findings).

---

## H. Deployment logging & diagnostics — ✅ DONE (2026-09-04)

| | Item | Notes |
|---|---|---|
| H1 | `common/lib.sh` | Shared library: `REPO_ROOT` anchoring (CWD-independent), `re_load_config`, `re_log_init/re_log/re_warn/re_die/re_run`, `re_export_tf_vars`, `re_require`. `RE_OFFLINE=1` allows credential-free validation inside the VM. |
| H2 | All deploy scripts log to `debug/` | `debug/<script>-<timestamp>.log`, plus a `<script>-latest.log` symlink. `debug/*` gitignored (`!debug/.gitkeep`). |
| H3 | `scripts/logs.sh` | Browse deployment logs: `list`, `last [script]`, `tail`, `errors` (greps all logs), `bundles`, `clean [days]`. |
| H4 | `scripts/get-logs.sh` | Collects **runtime** diagnostics into `debug/diag-<ts>/`, including **`rladmin status` / `info cluster` / `status databases`** (added 2026-09-07 — the collector was missing the single most useful Active-Active artefact): nodes, pods, events, svc/ingress/pvc, REC/RERC/REAADB/REDB YAML, operator + haproxy + RE pod logs, and **DNS resolution of the API and DB FQDNs** (the usual Active/Active failure cause). `--tail N`, `--cluster X`, `--archive`. Read-only. |
| H4b | `scripts/rladmin.sh` | Run `rladmin` on either cluster (or `--both`), any subcommand, plus `--shell` for the interactive prompt. Cloud-agnostic: pure kubectl exec into `rec-<cluster>-0`. |
| H4c | `scripts/k9s-cluster.sh` | k9s on cluster 1 or 2 with the gcloud identity pinned, so the GKE auth plugin does not authenticate as a different account than the deploy. |
| H5 | `scripts/verify-config.sh` | Proves `config.sh` satisfies every Terraform variable, per provider, **without cloud credentials** — runnable in the VM and in CI. |

---

## I. Operator tooling — backlog

| | Item | Sev | Notes |
|---|---|---|---|
| I1 | **Per-cloud quota/region finder.** A utility per provider that, given a machine type and a node count, reports which regions actually have enough quota to provision the demo. | 🟠 | **Recurring real-world pain**: a deploy fails mid-`tofu apply` on a quota error, after clusters are partly created, and the operator then hunts for a viable region by hand. Wanted: `./scripts/find-regions.sh --machine-type n1-standard-8 --nodes 6` printing eligible regions. Per cloud: GCP `gcloud compute regions describe` / `compute.googleapis.com` quotas (CPUS, CPUS_ALL_REGIONS, IN_USE_ADDRESSES, SSD_TOTAL_GB); AWS `service-quotas get-service-quota` (Running On-Demand Standard instances, vCPU-based) + `ec2 describe-instance-type-offerings` for availability; Azure `az vm list-usage` per location + `az vm list-skus --location` for SKU availability. Must account for the rig needing **2 regions × N nodes**, and check the machine type is even *offered* in the region (not just quota). Read-only, host-side (needs cloud creds). Feed the result back into `config.sh` regions. **Deferred — implement later.** |

---

## J. Deploy entry points — ✅ DONE (2026-09-04)

| | Item | Notes |
|---|---|---|
| J1 | `{gcp,aws,azure}-deploy.sh` (repo root) | One script per cloud, `--destroy` to tear down, plus `--plan-only`, `--yes`, `--skip-preflight`. Exit codes 0/1/2. Shared body in `common/deploy-lib.sh`. |
| J2 | Preflight | Tools, cloud CLI + auth (GCP: **application-default credentials**, not just `gcloud auth login`), project reachable, required APIs enabled, both regions valid **and** machine type actually offered there, DNS zone exists for `DNS_ZONE`, `config.sh` complete, `CLOUD_PROVIDER` matches the invoked script, `tofu validate`. Refuses to touch the cloud on any failure: *"nothing was changed"*. |
| J3 | Confirmation | Shows cloud/clusters/regions/machine/DNS/owner and requires typing `yes`. Refuses non-interactive runs without `--yes`. |
| J4 | Azure safety check | Fails if `AZURE_DNS_RESOURCE_GROUP` equals `AZURE_CLUSTER_RESOURCE_GROUP` — teardown would otherwise delete the DNS zone. |
| J5 | `docs/deployment.md` | Usage, what preflight verifies, per-cloud status, troubleshooting table. |
| J6 | **Identity pinning** | `config.sh` `GCP_ACCOUNT` (+ `AWS_PROFILE_NAME`, `AZURE_SUBSCRIPTION_ID`) → `re_cloud_select_account` exports `CLOUDSDK_CORE_ACCOUNT`/`AWS_PROFILE`/`ARM_SUBSCRIPTION_ID` **process-scoped**. Never mutates global CLI state. Auto-detects when unset: project-matching service account, else probes each credentialed account, else fails listing candidates. Fixes deploying as the wrong identity. |
| J7 | **Three error classes, not two** | `cloud_is_auth_error` (expired credential → blocking, one-line fix) vs `cloud_is_permission_error` (cannot verify → **not** blocking) vs verified-bad (blocking). An expired token used to be reported as *"project does not exist"*. Probed once, early, so the message appears once instead of per-check. |
| J8 | **GCP: CLI credential and ADC checked separately** | OpenTofu only uses ADC; `get-credentials.sh` and `dns-gcp.sh` only use the CLI account. Either can be broken independently. |
| J9 | Log path on every exit path | `re_log_init` installs an `EXIT` trap, so `re_die` and crashes also print `📄 log: …`. |
| J10a | **Per-cloud DNS zone** | `DNS_ZONE` was a single global value; it is now `GCP_DNS_ZONE`/`AWS_DNS_ZONE`/`AZURE_DNS_ZONE` normalised by the `case` block. Each cloud needs its own managed zone, and a shared one would make two simultaneous demos clash on `*.<cluster>` records. |
| J10b | **`GOOGLE_APPLICATION_CREDENTIALS` detection** | It overrides ADC for all client libraries, so it — not the CLI account, not `gcloud auth application-default login` — is the identity that deploys. The preflight now prints its `client_email`/`type` and **blocks when its `project_id` differs from `GCP_PROJECT_ID`** (would otherwise deploy to the wrong project silently). |
| J10c | Preflight speed | Machine-type availability was scanned across all zones (~33 s per region); now one zone is resolved then `machine-types describe` (~1 s). |
| J10d | **Optional `cloudasset` API** | Preflight detects it and offers to enable it (the only interactive prompt left, and non-blocking by design: declining, a non-TTY run, or missing `serviceusage.services.enable` all continue). Without it, `check-tags.sh` audits by name prefix only. |
| J10 | No secrets in logs | `diagnose-gcp.sh` reported token *presence* only; it previously wrote the access token verbatim into `debug/`. |

Note: no `deploy.env` — per the project rule, **all** configuration is in `config.sh`.

---

## K. Single-cluster mode for RDI / SQL demos — backlog (requested 2026-11-25)

Goal: reuse this rig as a plain **REC on one K8s cluster** (no Active-Active) to host a Redis RDI
demo: a SQL database (PostgreSQL, MySQL, …), RDI, Redis Insight, etc. The deploying side lives in
another project (its `ccvm`/`./demo`), which consumes what this one produces.

| | Item | Sev | Notes |
|---|---|---|---|
| K1 | ✅ **DONE 2026-11-27 (GCP)** — `gcp-deploy.sh --single [1\|2]` (ADR 0015): one cluster + one REC, no RERC/database; `--destroy` follows the Terraform state; selections that would delete a deployed cluster are refused. **Validated on GCP 2026-11-27:** `--single` deploy 9m08 (REC Running, no database), `--destroy` without a flag 7m37 (only cluster 1 removed, 5 resources), `--plan-only` 5 to add / 0 to destroy; the `moved {}` blocks applied to a live two-cluster state during its destroy. **Still open:** `aws`/`azure` (their `main.tf` always create two clusters); the plan "No changes" on a live two-cluster state; `RE_CLUSTERS` guard against a real narrower selection. | ✅ | `chaos.sh` refuses on a single cluster; the Flask console only shows the missing cluster as unreachable. |
| K2 | ✅ **DONE 2026-12-02 (as JSON, not `.env`)** — `scripts/cluster-info-json.sh` prints the facts as versioned JSON (`schemaVersion: 1`): kube context, how to load it, API server, REC state/version, REST URL, admin login, ingress address, database host suffix, capacity. Secrets included by default, `--no-secrets` to omit; `--output` writes a mode-600 file; no log file. A `.env` can be derived with `jq`. | ✅ | Contract: `docs/single-cluster.md` §7. |
| K3 | ✅ **DONE 2026-12-02** — the contract between this project and its consumer is `docs/single-cluster.md` §7 (field table, versioning rule, exit codes). | ✅ | A breaking change bumps `schemaVersion`. |
| K4 | Verify the REC meets **Redis Software 8.8+ with modules** (RDI requirement). Operator is pinned at `v8.2.0-13`; the REC image comes from that bundle. | 🟠 | Unverified. Likely needs an operator/REC bump and a `redisEnterpriseImageSpec` pin in `templates/rec.yaml`. Check with Context7 / redis-docs before changing. |
| K5 | Capacity profile for a single-cluster demo: REC 3 × 4 CPU/16 Gi leaves ~0 headroom for PostgreSQL + RDI + Insight on 3 × `n1-standard-8`. | 🟡 | Either a larger machine type / node count in this mode, or lower `RE_CPU`/`RE_MEMORY`. |
| K6 | Confirm the operator can manage `RedisEnterpriseDatabase` in **other namespaces** (`rdi`, `sql`, …). The bundle is applied with `-n $NS` and is namespace-scoped by default. | 🟠 | Needs the operator's multi-namespace setup (`ClusterRole` + `rec` cross-namespace config) — not wired today. |
| K7 | **Expose the Cluster Manager UI** on its own host (e.g. `ui.<rec>.<zone>` → `<rec>-ui:8443`, HTTPS/passthrough). The REC ingress only publishes the REST API (`api.*`, 9443) and the DBs, so there is no public UI today; the tunnel (`scripts/webui.sh`) is the only path. | 🟡 | Exposure is acceptable (ADR 0010). The `*.<rec>` wildcard already resolves, so only an Ingress object is needed — no new DNS record. Keep the tunnel working if the exposure is ever removed. |
| K8 | ✅ **DONE 2026-12-02** — `--destroy` removes the kubeconfig context of each destroyed cluster, then its cluster and user entries unless another context still uses them (`re_kube_forget`, only after a fully successful teardown; other contexts untouched). Checked against a real `kubectl` on a scratch kubeconfig. | ✅ | Was: a stale context made `05-get-cluster-info.sh` wait about a minute per call (2026-11-27). |

---

## L. Code-review follow-ups (2026-11-25)

Fixed in the same change: teardown pins the cloud account + reloads kubeconfig and counts an unreachable-but-still-existing cluster as a failure (`re_k8s_teardown` rc 3 + `re_cluster_in_state`); `--destroy` runs a minimal preflight and always enforces `CLOUD_PROVIDER == <cloud>-deploy.sh`; `common/dns-gcp.sh` is idempotent (`record-sets create|update|delete`, no `transaction.yaml`); step 03 sets the session timeout with `rladmin` inside the pod instead of `curl -k -u admin:pw`; Flask / `launch_test.sh` / benchmark use the REC name (`rec-a`) and the DB password (`common/appconfig.py`, `re_aa_db_password`). **None of it has run against a real cloud yet.**

| | Item | Sev | Notes |
|---|---|---|---|
| L1 | **Azure is unverified after these changes** (no subscription). Re-run create → chaos → destroy when access returns. Azure code paths were kept verbatim or additive (no DB password: `re_aa_db_password` is empty, Flask/benchmark connect without one). | 🟠 | Blocked on access. |
| L2 | **AWS: no EBS CSI driver / default StorageClass** (`aws_eks_addon` + IAM role missing) → REC PVCs stay Pending. | 🟠 | Deferred until GCP is finished (Milestone 3). Also chaos.sh has no AWS branch. |
| L3 | ✅ **DONE (2026-11-25)** — only the `Error:` text is classified, HTTP codes matched as whole numbers, `quotaExceeded` and bare `unavailable` removed. Tested on 10 cases (incl. `operation-17004500`). | 🟡 | `common/lib.sh`. |
| L4 | **Done and applied (2026-11-25).** Nodes run as `GCP_NODE_SERVICE_ACCOUNT`. `./gcp-setup.sh` (host, IAM admin, `--dry-run` first) creates the SA and the bindings from `config.sh` (`GCP_DEPLOYER_ROLES`, `GCP_ADMIN_ACCOUNT`); the 3 commands were run by hand once on the project. Details: `docs/gcp-iam.md`. **Still to prove:** `--plan-only` → deploy with the new SA. | 🟡 | The old demo must be destroyed first: changing the node SA replaces the node pool. |
| L5 | ✅ **DONE (2026-11-25)** — `_re_sed_escape` escapes `\`, `&`, `|`. Tested with `x&y|z\w`. | 🔵 | Only matters for odd `config.sh` values. |
| L6 | Step 05 prints secrets by default and `create-all.sh` tees them into `debug/*.log`. Accepted for a few-hours demo; revisit with B1 (print to the TTY only). | 🔵 | Do not share `debug/` or `get-logs.sh --archive` bundles. |
| L7 | First real `./gcp-deploy.sh --destroy`, then `./check-tags.sh --expect-empty`, to validate the teardown fixes. | 🔴 | The only proof that "one command down" works. |

---

## Recommended order

Revised to the confirmed priority: **GCP first, AWS second, Azure last** (no Azure access at
present). The product constraints are: **one command up, one command down**, DB / management UI /
status console **reachable from anywhere**, demo lifetime **2 hours to several weeks**, and
**security that does not cost usability**.

### Milestone 1 — GCP end-to-end
1. ~~**A3**~~ ✅ `re_export_tf_vars` — all TF_VAR_* from config.sh.
2. ~~**A2**~~ ✅ steps 02–05 anchored on `common/lib.sh`; run from any directory.
3. ~~**A1**~~ ✅ step 02 provider-agnostic — 0 direct cloud calls.
4. ~~**A5**~~ ✅ 0 defaults in every `variables.tf`.
5. ~~**A7**~~ ✅ teardown calls `common/dns-{aws,gcp}.sh`.
6. ~~**G1/G4/G5**~~ ✅ google 8.1.0, operator v8.2.0-13, K8s 1.36.
7. **🔴 NEXT — first real run on GCP, from the host:** `./gcp-deploy.sh --plan-only`,
   then without the flag. Everything above is
   verified credential-free (`tofu validate`, `verify-config.sh`, `helm template`,
   `kubeconform`, CWD-independence). None of it proves a deploy works: quotas, IAM, the
   google 5→8 behaviour changes and DNS delegation are all untested. This is **A10** for GCP
   and the only remaining gate for "1 command up".
8. **B1** — harden the public endpoint (TLS + strong DB password + ACLs) **without** losing
   reachability (ADR 0010). `GCP_REDIS_PORTS` already drops 8001/9443.
9. **D3** — make `launch_test.sh` assert the converged counter, so the core claim is
   machine-checked rather than eyeballed.

### Milestone 2 — CI, so none of it regresses
8. **D1** + **D2** — `shellcheck`, `ruff`, `tofu fmt -check`, `tofu validate` in CI and a
   pre-commit hook. All credential-free, so no cloud secrets needed. Would have caught the
   conflicts in `migration-status.md` §4 on the day they were introduced.

### Milestone 3 — AWS
9. **A8** (ELB `.hostname` vs `.ip` — note the new operator fixes AWS LB annotations),
    **A1** for `common/dns-aws.sh`, **A7** for Route53 cleanup, then **A10**.

### Milestone 4 — Azure, and cleanup
10. **A4** ✅ done (G3) — Azure now validates. Remaining: **A10** (needs access).
11. **E1** — delete the legacy root duplicates (safe once A4 lands), **E3** — fix `README.md`,
    **E4**–**E11** hygiene.

### Deferred
**A12** cross-cloud Active-Active (nice-to-have) · **B7** private clusters (rejected — conflicts
with "from anywhere") · **I1** quota/region finder (wanted, implement later) · section **F**
feature backlog.

## M. Client access to the AA database (found 2026-11-25, GCP) — BLOCKER for load tests

The deployed `aadb` rejects every client without a TLS client certificate:
`rladmin info db aadb` → `enforce_client_authentication: True`; `openssl s_client` →
`alert certificate required` (116). This breaks `redis-cli` AND the Python clients
(`flask/app.py`, `incr_key.py`, `redis_connectivity_benchmark.py`: `ssl_cert_reqs=None`, no client cert).
Contradicts ADR 0010 (password + TLS, no client certs to distribute).

Established facts:
- Routing/passthrough is fine. The ingress works **only if the client sends SNI**
  (`redis-cli --sni <db-host>`); without SNI HAProxy falls back to the API backend (HTTP reply, "got H").
- The REAADB CRD has **no** `enforceClientAuthentication` field (checked with `kubectl explain`);
  only `tlsMode` (disabled/enabled/replica_ssl) and `clientAuthenticationCertificates`.
  `tlsMode: disabled` is not an option (SNI passthrough needs TLS end to end).
- `rladmin tune db aadb enforce_client_authentication disabled` → `invalid token`.

To do:
- [x] M1. (DONE 2026-11-26: PUT /v1/bdbs/<uid> -> HTTP 200 on both instances, `rladmin info db` -> False.) Try the REST route (`PUT /v1/bdbs/<uid> {"enforce_client_authentication":"disabled"}` from inside
      `rec-*-0`, with the real cluster password; the first attempt used a placeholder, so it is UNTESTED).
      For an AA DB it may need `crdb-cli crdb update --default-db-config` instead.
- [ ] M2. Else try `clientAuthenticationCertificates` with a generated client cert and ship it to the clients.
- [x] M3. (DONE 2026-11-27: coded in step 04 `re_disable_client_auth`, a fresh deploy gave a working `redis-cli` with no manual step; the operator did not revert it.) Automate the working fix in step 04 (after `aadb` is active, both clusters); confirm the operator
      does not revert it on reconcile.
- [x] M4. (DONE; README rewritten 2026-11-27.) Step 05 now prints the working command: `redis-cli --insecure --sni <h> -u rediss://default:<pw>@<h>:443`.
      NOT `rediss://:<pw>@...` (WRONGPASS with redis-cli 8.8.0; `default:` works). AA replication A->B verified 2026-11-26. README still to do (doc-sync).
- [~] M5. `scripts/chaos.sh` validated on GCP 2026-11-27 (O3). Still to re-test on GCP: `launch_test.sh`, `redis_connectivity_benchmark.py`, `incr_key.py`.

## N. Speed (measured 2026-11-25 on GCP: deploy 13m15, destroy 14m38)

Deploy: preflight 1m, step 01 (tofu) 8m, step 02 4m, steps 03+04 43s.

Done 2026-11-26. Deploy re-measured 2026-11-27: **≈13 min** (08:53 → 09:06, unchanged: the inline pool and the parallel step 02 gained less than estimated). Destroy NOT re-measured:
- [x] N1. GKE node pool declared INSIDE `google_container_cluster` (was: default pool created, deleted ~1m38,
      then our pool created ~1m30, per cluster). Removed vars `initial_node_count`, `node_pool_timeout`
      (and `GCP_INITIAL_NODE_COUNT`, `GCP_NODE_POOL_TIMEOUT`); `GCP_CLUSTER_TIMEOUT` raised to 90m.
- [x] N2. Step 02 per-cluster work extracted to `scripts/02a-setup-cluster.sh`, run for both clusters in
      parallel, one log each (`debug/02a-setup-<rec>-*.log`).
- [x] N3. `sleep 10` before step 05 replaced by a poll on the database ingress.
- [x] N4. Preflight: `kubectl version` contacted the current cluster (31 s timeout on a stale context);
      now `kubectl version --client`. Remaining preflight cost: ~9 s name-collision check, ~3 s per API/region check.

To do — DESTROY (14m38):
- [x] N5. **Measured 2026-11-27: destroy 8m32** (was 14m38 on 2026-11-25) with the inline pool, on the first teardown driven by the Terraform state (`debug/gcp-destroy-20261127-174439.log`). (Superseded by N1) The separate node-pool deletion (2m40 in the 2026-11-25 destroy) disappears now that the
      pool is inline: deleting the cluster deletes it. Re-measure the destroy after the next cycle first.
- [ ] N6. K8s teardown (`re_k8s_teardown`, ~3 min) runs cluster after cluster: run phase `crs` on both,
      then phase `infra` on both in parallel (one log each), keeping the RERC-before-REC ordering.
- [ ] N7. Measure the first-deploy gap: image pulls on the 3 nodes (REC Running takes ~2 min).

## O. Chaos console (spec `docs/specs/chaos-webui.md`, brief `docs/product/brief.md`)

Done 2026-11-26/27 (tests: `./tests/run.sh`; validated on real GCP clusters 2026-11-27):
- [x] O1. Slice 1: quiet launcher/stop (`chaos-webui-*.sh`), localhost only, `debug=False`, logs in `debug/`.
- [x] O2. Slice 2: event channel + scenario banner + timeline; `chaos.sh --list/--scenario/--check-only/--no-prompt`,
      `region-recover`, health gate on both clusters, EXIT trap -> `ABORTED`.
- [x] O3. **Host validation DONE 2026-11-27** on GCP: `--check-only`, `pod` (51 s), `node` (270 s), `region` (427 s recovery, outage verified at 0 nodes), `region-recover` (173 s). Not yet validated: a full `pod,node,region` in ONE run with the final code; Azure.
- [ ] O4. Slice 3: Redis skin (`redis-brand-ui` / `redis-product-ui`) for 1800x1169 screen sharing, no CDN jQuery,
      mock-data mode so the page can be built and screenshotted without clusters.
- [x] O5a. Cluster primary shown per cluster (`/v1/nodes/status` role+hostname; the REST API says master/slave, the page says primary/replica), node roles and primary/replica shards. Not shown yet: the endpoint holder (needs `/v1/endpoints`, to verify).
- [ ] O5. Slice 4: indicators — RE nodes OK/total, K8s nodes Ready, REC pods Ready, per-region latency,
      replication lag/status from the REC REST API (`crdt_sources[].lag/status`), ops/s if cheap.
- [ ] O6. Fill `typical` durations in `flask/scenarios.py` after the first real runs.
- [ ] O7. Collapse the duplicated headline/scenario title in the banner; hide the data cards while a run is on?

Added 2026-11-27 (audit trail, health gate and what the first real runs taught):
- [x] O8. Audit trail: `debug/chaos-<ts>.log` + `.events.jsonl`, timed commands, state samples, richer snapshots, `RESULT` line (spec slice 2c).
- [x] O9. Health gate checks the cloud login first (`gcloud auth login <account>` hint); `node`/`region`/`region-recover` re-check it before touching the cloud.
- [x] O10. `region` injection verified against Kubernetes (0 nodes); the old instance wait matched no VM name and passed at once. GCE instances are found by label `goog-k8s-cluster-name`. A failed injection restores the pool (size + autoscaling).
- [ ] O11. **Unproven:** the 60 s `CHAOS_AUTOSCALER_SETTLE` before the resize. Before it, pods left Pending by the drain triggered `TriggeredScaleUp` and the pool regrew (nodes replaced, not removed). One passing run since; if it regresses, read the `cluster-autoscaler status` snapshot.
- [ ] O12. `--no-prompt` leaves the region down for only a few seconds: add a hold (`CHAOS_OUTAGE_HOLD`) if unattended runs must exercise the outage longer.
- [ ] O13. Unexplained replication delay A→B: 23 s after `pod`, 41 s after `node`, 1 s after `region`. Watch the console's sync-link lag during the next runs.
- [ ] O14. Operator `status.replicationStatus` stuck at `down` while `rladmin` and the data path are fine (seen 2026-11-26 after pod kills, once more 2026-11-27): root cause unknown; the gate treats it as a warning.
- [ ] O15. Merge the two `rladmin` calls of `rec_health_line` (≈ 2–3 s per probe); optional `--reset-roles` to place the cluster primary deterministically (`rladmin cluster master set`, untested).
- [ ] O16. Azure: re-run `pod`, `node`, `region` (L1) and AWS support (A6).

Code review 2026-11-27 (all fixed the same day, tests added):
- [x] R1. bash 5 required: `common/lib.sh` refuses an older bash with the fix (`brew install bash`, Homebrew first in `PATH`); every script uses `#!/usr/bin/env bash` (`redeploy.sh` was `#!/bin/bash`).
- [x] R2. `chaos.sh`: the wait for nodes after the region comes back is bounded (`CHAOS_NODES_TIMEOUT`, default `CHAOS_TIMEOUT`); `--scenario`/`--pod` without a value exit 2 with a message.
- [x] R3. Step 04: the REST look-up of the database retries (≈ 2 min) before failing: the peer instance is created asynchronously (`re_disable_client_auth` moved to `common/lib.sh`).
- [x] R4. Console: Kubernetes client and admin credentials cached 5 min (were rebuilt every poll, ≈ 4 times a second during a run); dropped on a REST 401; the database password is not cached when absent and is dropped on `WRONGPASS` (rig redeployed under a running console).
- [x] R5. Teardown: a Terraform state that cannot be read is no longer taken for "cluster gone" (`re_cluster_in_state` returns 0/1/2).
- [x] R6. Step 03 session-timeout `exec` names its container and keeps the cause in the warning.
- [x] R7. Executable bit restored on `common/lib.sh` and `config.sh`.

REC license (spec `docs/specs/rec-license.md`, ADR 0016) — implemented 2026-12-02:
- [x] P1. `RE_LICENSE_FILE1/2` + `RE_LICENSE_PUBKEY_FILE`; guard before any cloud call (file outside the repo, structure, offline decode: expiry, signature, cluster name); Secret `<rec>-license` + `licenseSecretName`; state in step 05, 02a log and `cluster-info-json.sh` (`rec.license`).
- [x] P1b. 2026-12-03, first real read on the two-cluster cluster: step 05 showed the trial (4 shards, 29 days) and exposed two things, fixed: an expired cloud login read as "secret not found" (now `re_require_cloud_login` in 05, `cluster-info-json.sh`, `webui.sh`, with the hint `gcloud auth login …`), and a configured-but-not-installed file was shown as licensed (the mode now follows what the cluster reports). A transient GKE 503 in `get-credentials.sh` is retried (4 attempts).
- [x] P2a. **Real run on GCP, valid license (2026-12-03, `debug/gcp-deploy-20261203-142926.log`)**: the preflight decoded the real file with the real public key on the macOS host (valid until 2027-01-02, 1000 shards, RAM 500 / flash 500); a re-run of the deploy on the RUNNING two-cluster rig (1m11s) installed Secrets `rec-a-license` / `rec-b-license`, the operator applied them to the live RECs, and the clusters report the same 1000 shards (RAM 500, flash 500); no license text in `debug/` or `yaml/`. The same file served both RECs.
- [x] P3. `openssl` on the macOS host: the decode ran there (P2a), so `pkeyutl -verifyrecover` (or the `rsautl` fallback) works with the host's openssl.
- [ ] P2. **Still to observe on a real cluster:** how the REC and `GET /v1/license` answer to a key they REJECT (expired, other cluster name). Needs a fresh cluster (a license cannot be removed): build with `RE_LICENSE_PUBKEY_FILE` empty and an expired file, read the answers, then destroy.
- [x] P4. Settled 2026-12-03: an INTERNAL license has **no `cluster_name`** at all (decoded: `owner`, `valid_from`, `valid_to`, `features`, `f`, `r`, `shards_limit`; the Cluster Manager shows "Cluster name: N/A"). Absent = not bound, which the code already handles; `*` stays accepted. A license WITH a name (customer licenses) is only checked as an exact FQDN: not seen on a real file yet.
- [ ] P5. The refusal cases (expired file, file inside the repo, relative path, no public key) were covered by tests with a throw-away key but **not replayed by hand on the host** (owner's choice, 2026-12-03): if one misbehaves, fix it then.

