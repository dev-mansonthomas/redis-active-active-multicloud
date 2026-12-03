#!/usr/bin/env bash
# scripts/cluster-info-json.sh: the machine-readable facts about the deployed cluster(s) (stubbed kubectl / tofu).
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
echo "▶ cluster-info-json"

STUBS="$ROOT/tests/shell/stubs"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
CFG="$ROOT/tests/shell/fixtures/gcp.config.sh"
SCRIPT="$ROOT/scripts/cluster-info-json.sh"
CL1=$(REPO_ROOT="$ROOT" bash -c ". '$CFG' >/dev/null 2>&1; echo \"\$CLUSTER1\"")
CL2=$(REPO_ROOT="$ROOT" bash -c ". '$CFG' >/dev/null 2>&1; echo \"\$CLUSTER2\"")

run_json() {  # run_json <name> <args...> -> OUT (stdout only), ERR, RC
  local name="$1"; shift
  STUB_DIR="$TMP/$name"; mkdir -p "$STUB_DIR"
  OUT=$(env STUB_DIR="$STUB_DIR" PATH="$STUBS:$PATH" RE_CONFIG_FILE="$CFG" DEBUG_DIR="$STUB_DIR/debug" \
        STUB_CONTEXTS="$CL1 $CL2" "$SCRIPT" "$@" 2>"$STUB_DIR/err" </dev/null)
  RC=$?
}
j() { printf '%s' "$OUT" | jq -r "$1"; }

# ---- single-cluster deployment (the state holds cluster 1) ---------------------------------------
STUB_TOFU_STATE='google_container_cluster.region1[0]' run_json single
assert_rc $RC 0 "single-cluster deployment: exit 0"
printf '%s' "$OUT" | jq -e . >/dev/null 2>&1 && ok "stdout is valid JSON, nothing else (no banner)" || bad "stdout is not pure JSON: ${OUT:0:120}"
assert_eq "$(j .schemaVersion)" "1" "schemaVersion 1 (the contract with the consumer)"
assert_eq "$(j .mode)" "single" "mode: single"
assert_eq "$(j '.clusters|length')" "1" "one cluster listed"
assert_eq "$(j '.clusters[0].index')" "1" "cluster index"
assert_eq "$(j '.clusters[0].kubeContext')" "$CL1" "kubeContext = the cloud cluster name"
assert_eq "$(j '.clusters[0].reachable')" "true" "reachable"
assert_contains "$(j '.clusters[0].getCredentialsCommand')" "gcloud container clusters get-credentials $CL1" "the command that loads the kubeconfig"
assert_eq "$(j '.clusters[0].kubeApiServer')" "https://34.9.9.9" "Kubernetes API server (from the kubeconfig)"
assert_eq "$(j .namespace)" "rec" "namespace"
assert_eq "$(j '.clusters[0].rec.name')" "rec-a" "REC name"
assert_eq "$(j '.clusters[0].rec.state')" "Running" "REC state (live)"
assert_eq "$(j '.clusters[0].rec.nodes')" "3" "REC nodes"
assert_eq "$(j '.clusters[0].rec.version')" "8.2.0-46.13" "Redis Enterprise version"
assert_eq "$(j '.clusters[0].rec.apiUrl')" "https://api.rec-a.$(j .dnsZone)" "REST API / UI URL through the ingress"
assert_eq "$(j '.clusters[0].rec.dbFqdnSuffix')" "-db.rec-a.$(j .dnsZone)" "suffix of the database hosts"
assert_eq "$(j '.clusters[0].rec.internalFqdn')" "rec-a.rec.svc.cluster.local" "in-cluster FQDN"
assert_eq "$(j '.clusters[0].rec.adminUsername')" "demo" "admin username"
assert_eq "$(j '.clusters[0].rec.adminPassword')" "s3cret" "admin password (included by default)"
assert_eq "$(j '.clusters[0].ingress.address')" "34.1.2.3" "ingress load balancer address"
assert_eq "$(j '.clusters[0].capacity.recNodes')" "3" "capacity: REC nodes"
assert_eq "$(j '.activeActiveDatabase')" "null" "no Active-Active database in single mode"
assert_not_contains "$OUT" "\"$CL2\"" "the cluster that is not deployed is not mentioned"

# ---- the license state (never the license) ------------------------------------------------------
assert_eq "$(j '.clusters[0].rec.license.reachable')" "true" "rec.license is present and reachable"
assert_eq "$(j '.clusters[0].rec.license.mode')" "trial" "rec.license.mode (4 shards, no file configured)"
assert_eq "$(j '.clusters[0].rec.license.shardsLimit')" "4" "rec.license.shardsLimit"
assert_eq "$(j '.clusters[0].rec.license.expirationDate')" "2026-12-31T00:00:00Z" "rec.license.expirationDate"
assert_eq "$(printf '%s' "$OUT" | jq '[.. | objects | select(has("key"))] | length')" "0" "no 'key' field anywhere in the JSON"
assert_eq "$(j '.clusters[0].rec.license | has("license")')" "false" "the license object has no 'license' text field"
assert_not_contains "$OUT" "SECRET-LICENSE-TEXT" "the license text is nowhere in the output"

# ---- --no-secrets -----------------------------------------------------------------------------
STUB_TOFU_STATE='google_container_cluster.region1[0]' run_json nosecret --no-secrets
assert_rc $RC 0 "--no-secrets: exit 0"
assert_eq "$(j '.clusters[0].rec.adminPassword')" "null" "--no-secrets: password is null"
assert_not_contains "$OUT" "s3cret" "--no-secrets: the password appears nowhere"
assert_eq "$(j .secretsIncluded)" "false" "--no-secrets: says so"
assert_eq "$(j '.clusters[0].rec.adminUsername')" "demo" "...the login name stays"

# ---- selecting the cluster ------------------------------------------------------------------
STUB_TOFU_STATE=$'google_container_cluster.region1[0]\ngoogle_container_cluster.region2[0]' run_json both
assert_eq "$(j .mode)" "active-active" "two clusters in the state: mode active-active"
assert_eq "$(j '.clusters|length')" "2" "...both listed"
assert_eq "$(j '.activeActiveDatabase.name')" "$(REPO_ROOT="$ROOT" bash -c ". '$CFG' >/dev/null 2>&1; echo \"\$AA_DB_NAME\"")" "...with the Active-Active database"
assert_eq "$(j '.activeActiveDatabase.password')" "dbpw" "...and its password"
STUB_TOFU_STATE=$'google_container_cluster.region1[0]\ngoogle_container_cluster.region2[0]' run_json only2 --cluster 2
assert_eq "$(j '.clusters|length')" "1" "--cluster 2: only that cluster"
assert_eq "$(j '.clusters[0].kubeContext')" "$CL2" "...cluster 2"
assert_eq "$(j '.clusters[0].rec.name')" "rec-b" "...rec-b"
run_json bad --cluster 3; assert_rc $RC 2 "--cluster 3 is refused (2)"
run_json bad2 --nonsense; assert_rc $RC 2 "unknown option (2)"

# ---- an unreachable cluster is reported, not hidden ------------------------------------------
STUB_TOFU_STATE='google_container_cluster.region1[0]' STUB_UNREACHABLE="$CL1" run_json down
assert_rc $RC 1 "unreachable cluster: exit 1 (the JSON is still printed)"
assert_eq "$(j '.clusters[0].reachable')" "false" "reachable: false"
assert_eq "$(j '.clusters[0].rec.state')" "null" "live fields are null"
assert_eq "$(j '.clusters[0].rec.apiUrl')" "https://api.rec-a.$(j .dnsZone)" "...configured fields are still there"

# ---- --output: a file only the owner can read ------------------------------------------------
STUB_TOFU_STATE='google_container_cluster.region1[0]' run_json tofile --output "$TMP/info.json"
assert_rc $RC 0 "--output: exit 0"
assert_eq "$OUT" "" "--output: nothing on stdout"
assert_eq "$(jq -r .mode "$TMP/info.json")" "single" "--output: the file holds the JSON"
perm=$(stat -c %a "$TMP/info.json" 2>/dev/null || stat -f %Lp "$TMP/info.json")
assert_eq "$perm" "600" "--output: mode 600 (it holds the admin password)"

# ---- the password never reaches a log file -----------------------------------------------------
STUB_TOFU_STATE='google_container_cluster.region1[0]' run_json nolog
grep -rq "s3cret" "$STUB_DIR/debug" 2>/dev/null && bad "the password was written to debug/" || ok "no log file written, the password is not in debug/"

finish
