#!/usr/bin/env bash
# ============================================================================
# cluster-info-json.sh — the facts about the deployed cluster(s), as JSON
# ============================================================================
# For a PROGRAM that builds on this rig (e.g. the RDI project: it starts a single
# cluster with `gcp-deploy.sh --single`, then deploys PostgreSQL, RDI, Redis Insight
# on it). Human version: scripts/05-get-cluster-info.sh.
#
#   ./scripts/cluster-info-json.sh                      # clusters of the Terraform state, JSON on stdout
#   ./scripts/cluster-info-json.sh --cluster 2          # only cluster 2
#   ./scripts/cluster-info-json.sh --no-secrets         # no password in the output
#   ./scripts/cluster-info-json.sh --output info.json   # write a file (mode 600) instead of stdout
#   ./scripts/cluster-info-json.sh --compact            # one line
#
# stdout is ONLY the JSON (diagnostics go to stderr); no log file is written, because
# the output holds the admin password. Exit: 0 all clusters reachable, 1 at least one
# unreachable (the JSON is still printed, `reachable` says which), 2 bad usage.
#
# The shape is a versioned contract (`schemaVersion`): docs/single-cluster.md §7.
# Run from anywhere. Read-only. HOST ONLY (needs kubectl contexts and cloud login).
# ============================================================================

set -uo pipefail

_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../common/lib.sh"
if [ ! -r "$_LIB" ]; then
  echo "FATAL: cannot read $_LIB" >&2
  exit 1
fi
# shellcheck source=../common/lib.sh
. "$_LIB" || { echo "FATAL: failed to load $_LIB" >&2; exit 1; }

SHOW_SECRETS=1
ONLY=""
OUTPUT=""
COMPACT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-secrets|--hide-secrets) SHOW_SECRETS=0 ;;
    --compact)   COMPACT=1 ;;
    --cluster)   [ $# -ge 2 ] || { echo "--cluster needs 1 or 2" >&2; exit 2; }; ONLY="$2"; shift ;;
    --output)    [ $# -ge 2 ] || { echo "--output needs a file name" >&2; exit 2; }; OUTPUT="$2"; shift ;;
    -h|--help)   sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done
case "$ONLY" in ""|1|2) ;; *) echo "--cluster must be 1 or 2" >&2; exit 2 ;; esac

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }

# config.sh prints a summary banner on stdout: keep stdout for the JSON only.
re_load_config >/dev/null 2>&1 || { echo "cannot load config.sh (cp config.example.sh config.sh)" >&2; exit 1; }
# Pin the cloud identity like the other host scripts (GKE's kubectl plugin uses the active gcloud account).
re_cloud_select_account >/dev/null 2>&1 || true
re_require_cloud_login || exit 1

if [ -n "$ONLY" ]; then export RE_CLUSTERS="$ONLY"; else re_resolve_clusters 2>/dev/null; fi
SELECTED=$(re_selected_indexes) || exit 2

kc() { local ctx="$1"; shift; kubectl --context="$ctx" --request-timeout=15s "$@"; }

# get_credentials_command <index> — how to load the kubeconfig context of that cluster.
get_credentials_command() {
  local ctx region rg
  ctx=$(re_cluster_name "$1"); region=$(re_region_of "$1")
  case "$CLOUD_PROVIDER" in
    gcp)   echo "gcloud container clusters get-credentials $ctx --region $region --project ${GCP_PROJECT_ID:-}" ;;
    aws)   echo "aws eks update-kubeconfig --name $ctx --region $region --alias $ctx" ;;
    azure) rg="${CLUSTER_RESOURCE_GROUP:-}"; echo "az aks get-credentials --name $ctx --resource-group $rg --context $ctx" ;;
  esac
}

# cluster_json <index> — one JSON object (live facts are null when the cluster does not answer).
cluster_json() {
  local i="$1" ctx rec region zones_var zones reachable=false
  local state="" nodes="" version="" license="" user="" pass="" addr="" server="" k8s_nodes="" dbhosts="" lic='{"reachable":false}'
  ctx=$(re_cluster_name "$i"); rec=$(re_rec_name "$i"); region=$(re_region_of "$i")
  zones_var="GCP_ZONES$i"; zones=$(re_to_tf_list "${!zones_var:-}")
  [ -n "$zones" ] || zones='[]'

  if kc "$ctx" get ns "$NS" -o name >/dev/null 2>&1; then
    reachable=true
    # `kubectl get rec` columns: NAME NODES SHARDS VERSION STATE SPEC-STATUS LICENSE-STATE LICENSE-EXPIRATION AGE
    read -r _ nodes _ version state _ _ license _ < <(kc "$ctx" -n "$NS" get rec "$rec" --no-headers 2>/dev/null)
    user=$(kc "$ctx" -n "$NS" get secret "$rec" -o jsonpath='{.data.username}' 2>/dev/null | re_b64_decode 2>/dev/null) || user=""
    if [ "$SHOW_SECRETS" -eq 1 ]; then
      pass=$(kc "$ctx" -n "$NS" get secret "$rec" -o jsonpath='{.data.password}' 2>/dev/null | re_b64_decode 2>/dev/null) || pass=""
    fi
    addr=$(re_ingress_address "$ctx" ingress-controller haproxy-ingress)
    server=$(kc "$ctx" config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null) || server=""
    k8s_nodes=$(kc "$ctx" get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
    lic=$(re_license_status "$i" 2>/dev/null) || lic='{"reachable":false}'
    dbhosts=$(kc "$ctx" -n "$NS" get ingress -o jsonpath='{range .items[*].spec.rules[*]}{.host}{"\n"}{end}' 2>/dev/null | grep -- '-db\.' || true)
  else
    echo "cluster $i: context '$ctx' does not answer (not deployed, or kubeconfig not loaded: $(get_credentials_command "$i"))" >&2
  fi

  jq -n \
    --argjson index "$i" --arg name "$ctx" --arg region "$region" --argjson zones "$zones" \
    --argjson reachable "$reachable" --arg getcreds "$(get_credentials_command "$i")" --arg server "$server" \
    --arg rec "$rec" --arg ns "$NS" --arg zone "$DNS_ZONE" --arg state "$state" --arg nodes "$nodes" \
    --arg version "$version" --arg license "$license" --arg user "$user" --arg pass "$pass" \
    --arg addr "$addr" --arg k8s_nodes "$k8s_nodes" --arg dbhosts "$dbhosts" --argjson lic "$lic" \
    --arg machine "${INSTANCE_TYPE:-}" --argjson re_nodes "${RE_NODES:-3}" \
    --arg cpu "${RE_CPU:-}" --arg mem "${RE_MEMORY:-}" '
    def nul: if . == "" then null else . end;
    {
      index: $index, name: $name, region: $region, zones: $zones,
      kubeContext: $name, reachable: $reachable,
      getCredentialsCommand: $getcreds, kubeApiServer: ($server | nul),
      rec: {
        name: $rec, namespace: $ns,
        state: ($state | nul), nodes: (if $nodes == "" then null else ($nodes | tonumber? // null) end),
        version: ($version | nul), licenseExpiration: ($license | nul),
        internalFqdn: "\($rec).\($ns).svc.cluster.local",
        apiHost: "api.\($rec).\($zone)", apiUrl: "https://api.\($rec).\($zone)",
        dbFqdnSuffix: "-db.\($rec).\($zone)",
        uiService: "\($rec)-ui", uiPort: 8443,
        adminSecret: $rec, adminUsername: ($user | nul), adminPassword: ($pass | nul),
        databaseHosts: ($dbhosts | split("\n") | map(select(. != ""))),
        license: $lic
      },
      ingress: { class: "haproxy", namespace: "ingress-controller", service: "haproxy-ingress",
                 address: ($addr | nul), wildcardRecord: "*.\($rec).\($zone)" },
      capacity: { machineType: ($machine | nul), k8sNodes: (if $k8s_nodes == "" then null else ($k8s_nodes | tonumber? // null) end),
                  recNodes: $re_nodes, cpuPerRecNode: ($cpu | nul), memoryPerRecNode: ($mem | nul) }
    }'
}

CLUSTERS_JSON="[]"
for i in $SELECTED; do
  CLUSTERS_JSON=$(printf '%s' "$CLUSTERS_JSON" | jq --argjson c "$(cluster_json "$i")" '. + [$c]')
done

MODE=single; AA_JSON=null
if [ "$(printf '%s' "$SELECTED" | wc -w | tr -d ' ')" -gt 1 ]; then
  MODE=active-active
  aa_pw=""
  [ "$SHOW_SECRETS" -eq 0 ] || aa_pw=$(re_aa_db_password "$(re_cluster_name "${SELECTED%% *}")")
  AA_JSON=$(printf '%s' "$CLUSTERS_JSON" | jq --arg name "$AA_DB_NAME" --arg pw "$aa_pw" '
    { name: $name, port: 443, username: "default", password: (if $pw == "" then null else $pw end),
      hosts: [ .[].rec.databaseHosts[] | select(startswith($name + "-db.")) ] }')
fi

RESULT=$(jq -n --argjson clusters "$CLUSTERS_JSON" --argjson aa "$AA_JSON" \
  --arg mode "$MODE" --arg cloud "$CLOUD_PROVIDER" --arg project "${GCP_PROJECT_ID:-}" --arg zone "$DNS_ZONE" \
  --arg ns "$NS" --arg owner "${owner:-}" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson secrets "$([ "$SHOW_SECRETS" -eq 1 ] && echo true || echo false)" '
  def nul: if . == "" then null else . end;
  { schemaVersion: 1, generatedAt: $now, cloud: $cloud, mode: $mode,
    project: (if $cloud == "gcp" then ($project | nul) else null end),
    dnsZone: $zone, namespace: $ns, owner: ($owner | nul), secretsIncluded: $secrets,
    clusters: $clusters, activeActiveDatabase: $aa }')

if [ "$COMPACT" -eq 1 ]; then RESULT=$(printf '%s' "$RESULT" | jq -c .); fi

if [ -n "$OUTPUT" ]; then
  ( umask 077; printf '%s\n' "$RESULT" > "$OUTPUT" ) || { echo "cannot write $OUTPUT" >&2; exit 1; }
  chmod 600 "$OUTPUT" 2>/dev/null || true
  echo "written to $OUTPUT (mode 600)" >&2
else
  printf '%s\n' "$RESULT"
fi

# cluster_json runs in a subshell: count the unreachable clusters from its result
UNREACHABLE=$(printf '%s' "$CLUSTERS_JSON" | jq '[.[] | select(.reachable == false)] | length')
[ "$UNREACHABLE" -eq 0 ]
