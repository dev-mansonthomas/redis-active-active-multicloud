#!/usr/bin/env bash
# shellcheck shell=bash
# ============================================================================
# common/license.sh — Redis Enterprise license: file rules, offline decoding,
# installation into the REC, state reporting.   Spec: docs/specs/rec-license.md
# ============================================================================
# Sourced by common/lib.sh. Rules that hold everywhere in this file:
#   * the license TEXT is read only by `openssl`/`kubectl --from-file` and by the cluster;
#     it is never printed, logged, kept in a variable that is echoed, or put in argv;
#   * the REST answer of the cluster (which contains the text) goes straight into `jq`
#     with a whitelist, in the same pipeline;
#   * nothing here needs a cloud login: only kubectl contexts (status/apply) and openssl.
#
# Configuration (config.sh): RE_LICENSE_FILE1, RE_LICENSE_FILE2 (one file per cluster, a
# license is valid for one cluster unless it carries cluster_name "*"), and
# RE_LICENSE_PUBKEY_FILE (PEM public key of the license signer; empty = no offline checks).
# ============================================================================

_RE_LIC_START='----- LICENSE START -----'
_RE_LIC_END='----- LICENSE END -----'

# jq helpers shared by the two mappings (file JSON and cluster REST JSON) so both give one shape.
_RE_LIC_JQ_DEFS='
def num: if type=="number" then . elif type=="string" then (tonumber? // null) else null end;
def str: if type=="string" and length>0 then . else null end;
def ts: try fromdateiso8601 catch null;
def left($to; $now): if ($to != null) and (($to|ts) != null) and (($now|ts) != null) then ((($to|ts) - ($now|ts)) / 86400 | floor) else null end;
def alive($to; $now): if ($to != null) and (($to|ts) != null) and (($now|ts) != null) then (($to|ts) > ($now|ts)) else null end;
def feats: if type=="string" then (split(",") | map(gsub("^\\s+|\\s+$";"")) | map(select(. != ""))) elif type=="array" then . else [] end;
'

_re_lic_now() { printf '%s' "${RE_LICENSE_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"; }

# re_license_file <index> — the configured file of that cluster, ~ expanded. Empty = none.
re_license_file() {
  local v
  case "$1" in
    1) v="${RE_LICENSE_FILE1:-}" ;;
    2) v="${RE_LICENSE_FILE2:-}" ;;
    *) return 2 ;;
  esac
  [ -n "$v" ] || return 0
  # shellcheck disable=SC2088  # the literal "~" is what we are matching
  case "$v" in
    "~"|"~/"*) v="$HOME${v#\~}" ;;
  esac
  printf '%s' "$v"
}

# re_license_resolve <path> — canonical path: symlinks (file and directories) and `..` resolved.
# No GNU realpath (macOS). The file itself may not exist; its directory must.
re_license_resolve() {
  local p="$1" dir target n=0
  while [ -L "$p" ] && [ "$n" -lt 20 ]; do
    target=$(readlink "$p")
    case "$target" in
      /*) p="$target" ;;
      *)  p="$(dirname "$p")/$target" ;;
    esac
    n=$((n + 1))
  done
  dir=$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s' "${dir%/}" "$(basename "$p")"
}

# re_license_name_matches <cluster_name from the license> <REC FQDN> — 0 = the license may serve that REC.
# Empty = not bound to a name; "*" = any domain; anything else = exact FQDN (no other pattern syntax).
re_license_name_matches() {
  case "$1" in
    ""|"*") return 0 ;;
    "$2")   return 0 ;;
    *)      return 1 ;;
  esac
}

# re_license_rec_fqdn <index> — the name a license request must carry for that REC.
re_license_rec_fqdn() { printf '%s.%s.svc.cluster.local' "$(re_rec_name "$1")" "$NS"; }

# _re_lic_recover <pubkey> <blob> — the JSON signed inside the RSA block (PKCS#1 v1.5, block type 1:
# what license.html does with forge's rsa.decrypt(…, publicKey, true)). Exit 1 when it does not verify.
_re_lic_recover() {
  if openssl pkeyutl -help 2>&1 | grep -q verifyrecover; then
    openssl pkeyutl -verifyrecover -pubin -inkey "$1" -in "$2" 2>/dev/null
  else
    openssl rsautl -verify -pubin -inkey "$1" -in "$2" 2>/dev/null   # LibreSSL / old OpenSSL
  fi
}

# re_license_inspect <file> — offline decode with the public key; prints the whitelisted object (never the text).
#   0 ok · 1 signature does not verify / not a license · 2 key or tool problem · 3 skipped (no public key)
re_license_inspect() {
  local f="$1" key="${RE_LICENSE_PUBKEY_FILE:-}"
  [ -n "$key" ] || return 3
  [ -r "$key" ] || return 2
  command -v openssl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 2
  openssl pkey -pubin -in "$key" -noout >/dev/null 2>&1 || return 2
  (
    umask 077
    tmp=$(mktemp -d) || exit 2
    trap 'rm -rf "$tmp"' EXIT
    sed -e "s/$_RE_LIC_START//" -e "s/$_RE_LIC_END//" "$f" | tr -d '[:space:]' | re_b64_decode > "$tmp/blob" 2>/dev/null || exit 1
    [ -s "$tmp/blob" ] || exit 1
    _re_lic_recover "$key" "$tmp/blob" > "$tmp/json" || exit 1
    jq -e 'type == "object"' "$tmp/json" >/dev/null 2>&1 || exit 1
    jq --arg now "$(_re_lic_now)" "$_RE_LIC_JQ_DEFS"'
      (.valid_to | str) as $to
      | {
          source: "file",
          valid: alive($to; $now),
          activationDate: (.valid_from | str),
          expirationDate: $to,
          daysLeft: left($to; $now),
          shardsLimit: (.shards_limit | num),
          ramShardsLimit: (.r | num),
          flashShardsLimit: (.f | num),
          features: (.features | feats),
          owner: (.owner | str),
          clusterName: (.cluster_name | str)
        }' "$tmp/json"
  )
}

# re_license_guard [index…] — everything that can be checked on this machine, before any cloud call.
# Default: the selected clusters. 0 ok · 2 refused. One line per cluster, same icon as step 05:
#   🎫 rec-a: ✅ …   🎫 rec-a: ❌ …   (⚠️ warning, ℹ️ information) — all on stderr.
# RE_LICENSE_QUIET=1 silences the ✅/ℹ️ lines (step 02a repeats the guard).
re_license_guard() {
  local idx="$*" i f bad=0 root real mode info rc key="${RE_LICENSE_PUBKEY_FILE:-}" fqdn name days to rec
  [ -n "$idx" ] || idx=$(re_selected_indexes) || return 2
  root=$(cd -P "$REPO_ROOT" 2>/dev/null && pwd -P) || root="$REPO_ROOT"
  _lic_ok()   { [ -n "${RE_LICENSE_QUIET:-}" ] || echo "🎫 $rec: ✅ $*" >&2; }
  _lic_info() { [ -n "${RE_LICENSE_QUIET:-}" ] || echo "🎫 $rec: ℹ️  $*" >&2; }
  _lic_warn() { echo "🎫 $rec: ⚠️  $*" >&2; }
  _lic_bad()  { echo "🎫 $rec: ❌ $*" >&2; bad=1; }

  if [ -n "$key" ]; then
    if [ ! -r "$key" ] || ! openssl pkey -pubin -in "$key" -noout >/dev/null 2>&1; then
      echo "🎫 ❌ RE_LICENSE_PUBKEY_FILE: '$key' is not a readable PEM public key" >&2
      bad=1
    fi
  fi

  for i in $idx; do
    rec=$(re_rec_name "$i")
    f=$(re_license_file "$i")
    if [ -z "$f" ]; then
      _lic_info "no license file configured (RE_LICENSE_FILE$i): the REC will run in trial mode (30 days, 4 shards)"
      continue
    fi
    # --- path rules
    case "$f" in
      /*) ;;
      *) _lic_bad "RE_LICENSE_FILE$i: '$f' is not an absolute path (use /full/path or ~/path)"; continue ;;
    esac
    if real=$(re_license_resolve "$f"); then
      case "$real/" in
        "$root"/*) _lic_bad "RE_LICENSE_FILE$i: '$f' resolves to '$real', which is inside the project ($root): a license must stay outside the repository"; continue ;;
      esac
    fi
    if [ ! -f "$f" ]; then _lic_bad "RE_LICENSE_FILE$i: '$f' is not a regular file"; continue; fi
    if [ ! -r "$f" ]; then _lic_bad "RE_LICENSE_FILE$i: '$f' is not readable"; continue; fi
    if [ ! -s "$f" ]; then _lic_bad "RE_LICENSE_FILE$i: '$f' is empty"; continue; fi
    if ! grep -qF -- "$_RE_LIC_START" "$f" || ! grep -qF -- "$_RE_LIC_END" "$f"; then
      _lic_bad "RE_LICENSE_FILE$i: '$f' does not look like a Redis Enterprise license (no '$_RE_LIC_START' / '$_RE_LIC_END')"
      continue
    fi
    mode=$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f" 2>/dev/null || echo 600)
    if [ $(( 8#$mode & 8#044 )) -ne 0 ]; then
      _lic_warn "RE_LICENSE_FILE$i: '$f' is readable by others (mode $mode): chmod 600 it"
    fi

    # --- offline decoding (needs the public key)
    if [ -z "$key" ]; then
      _lic_info "license file structure OK; decoding skipped: RE_LICENSE_PUBKEY_FILE is not set (the cluster will be the judge)"
      continue
    fi
    info=$(re_license_inspect "$f"); rc=$?
    if [ "$rc" -ne 0 ]; then
      _lic_bad "RE_LICENSE_FILE$i: '$f' is not a valid Redis Enterprise license (the signature does not verify with RE_LICENSE_PUBKEY_FILE)"
      continue
    fi
    to=$(printf '%s' "$info" | jq -r '.expirationDate // empty')
    days=$(printf '%s' "$info" | jq -r '.daysLeft // empty')
    name=$(printf '%s' "$info" | jq -r '.clusterName // empty')
    fqdn=$(re_license_rec_fqdn "$i")
    if [ "$(printf '%s' "$info" | jq -r '.valid')" = "false" ]; then
      _lic_bad "license expired on ${to%%T*}: provide a new file in RE_LICENSE_FILE$i, or set it to empty to run in trial mode"
      continue
    fi
    if ! re_license_name_matches "$name" "$fqdn"; then
      _lic_bad "license issued for '$name' but this REC is '$fqdn' (use a license for that name, or one with cluster_name *)"
      continue
    fi
    if [ -n "$days" ] && [ "$days" -lt 14 ]; then
      _lic_warn "license expires in $days days (${to%%T*})"
    fi
    _lic_ok "license valid until ${to%%T*} (${days:-?} days) — $(printf '%s' "$info" | jq -r '.shardsLimit // "?"') shards (RAM $(printf '%s' "$info" | jq -r '.ramShardsLimit // "?"'), flash $(printf '%s' "$info" | jq -r '.flashShardsLimit // "?"'))"
  done

  unset -f _lic_ok _lic_info _lic_warn _lic_bad
  [ "$bad" -eq 0 ] || return 2
}

# re_license_apply <context> <rec> <file> — the Secret <rec>-license (key "license") the REC points to.
# The text travels file -> kubectl -> pipe -> kubectl: never argv, never a log. Server-side apply so that no
# copy of it is kept in a last-applied annotation.
re_license_apply() {
  local ctx="$1" rec="$2" file="$3"
  kubectl --context="$ctx" -n "$NS" create secret generic "$rec-license" --from-file=license="$file" \
      --dry-run=client -o yaml 2>/dev/null \
    | kubectl --context="$ctx" -n "$NS" apply --server-side --force-conflicts -f - >/dev/null 2>&1
}

# re_license_rec_line <index> — the line templates/rec.yaml gets in {{LICENSE_LINE}}.
re_license_rec_line() {
  [ -n "$(re_license_file "$1")" ] || return 0
  printf 'licenseSecretName: %s-license' "$(re_rec_name "$1")"
}

# re_license_index_of_rec <rec name> — 1 or 2 (empty when unknown).
re_license_index_of_rec() {
  case "$1" in
    "${REC_NAME1:-}") echo 1 ;;
    "${REC_NAME2:-}") echo 2 ;;
  esac
}

# re_license_status <index> — what the CLUSTER says (GET /v1/license), as one whitelisted JSON object.
re_license_status() {
  local i="$1" ctx rec user pass raw code body cfg=false
  ctx=$(re_cluster_name "$i"); rec=$(re_rec_name "$i")
  [ -z "$(re_license_file "$i")" ] || cfg=true
  user=$(kubectl --context="$ctx" --request-timeout=20s -n "$NS" get secret "$rec" -o jsonpath='{.data.username}' 2>/dev/null | re_b64_decode 2>/dev/null) || user=""
  pass=$(kubectl --context="$ctx" --request-timeout=20s -n "$NS" get secret "$rec" -o jsonpath='{.data.password}' 2>/dev/null | re_b64_decode 2>/dev/null) || pass=""
  if [ -z "$user" ]; then echo '{"reachable":false}'; return 0; fi
  # credentials on stdin (curl -K -), never on a command line
  raw=$(printf 'user = "%s:%s"\n' "$user" "$pass" \
        | kubectl --context="$ctx" --request-timeout=20s -n "$NS" exec -i "$rec-0" -c redis-enterprise-node -- \
            curl -sk -K - -w '\n%{http_code}' https://localhost:9443/v1/license 2>/dev/null) || raw=""
  code="${raw##*$'\n'}"
  body="${raw%$'\n'*}"
  case "$code" in
    200)
      printf '%s' "$body" | jq -c --arg now "$(_re_lic_now)" --argjson cfg "$cfg" "$_RE_LIC_JQ_DEFS"'
        (.expiration_date | str) as $to
        | (.shards_limit | num) as $lim
        | {
            source: "cluster", reachable: true, installed: true, configured: $cfg,
            mode: (if ($lim != null and $lim <= 4) then "trial" elif $cfg then "licensed" else "licensed-outside-rig" end),
            valid: (if has("expired") and .expired == true then false else alive($to; $now) end),
            expired: (if has("expired") then .expired else null end),
            activationDate: (.activation_date | str),
            expirationDate: $to,
            daysLeft: left($to; $now),
            shardsLimit: $lim,
            ramShardsLimit: (.ram_shards_limit | num),
            flashShardsLimit: (.flash_shards_limit | num),
            ramShardsInUse: (.ram_shards_in_use | num),
            flashShardsInUse: (.flash_shards_in_use | num),
            features: (.features | feats),
            owner: (.owner | str),
            clusterName: (.cluster_name | str)
          }' 2>/dev/null || echo '{"reachable":false}'
      ;;
    404) printf '{"source":"cluster","reachable":true,"installed":false,"configured":%s,"mode":null,"valid":false}\n' "$cfg" ;;
    *)   echo '{"reachable":false}' ;;
  esac
}

# re_license_summary <index> — one human line about the license of that cluster's REC (the icon of step 05).
re_license_summary() {
  local i="$1" rec st
  rec=$(re_rec_name "$i")
  st=$(re_license_status "$i")
  printf '%s' "$st" | jq -r --arg rec "$rec" '
    def d: if . == null then "?" else (.[0:10]) end;
    def limits: if (.ramShardsLimit != null or .flashShardsLimit != null) then " (RAM \(.ramShardsLimit // "?"), flash \(.flashShardsLimit // "?"))" else "" end;
    if .reachable != true then "🎫 \($rec): ❓ license state unknown (the cluster does not answer)"
    elif .installed == false then "🎫 \($rec): ❌ no license installed"
    elif .valid == false then "🎫 \($rec): ❌ license EXPIRED on \(.expirationDate | d) — destroy and rebuild with a new file (or none, for trial mode)"
    elif .mode == "trial" then
      "🎫 \($rec): " + (if .configured then "⚠️  TRIAL mode — a license file is configured but not installed yet (run the deploy again)" else "✅ trial mode — no license file configured" end)
      + " — expires \(.expirationDate | d) (\(.daysLeft // "?") days), \(.shardsLimit // "?") shards, \((.ramShardsInUse // 0) + (.flashShardsInUse // 0)) in use"
    else "🎫 \($rec): ✅ license valid until \(.expirationDate | d) (\(.daysLeft // "?") days) — \(.shardsLimit // "?") shards\(limits), \((.ramShardsInUse // 0) + (.flashShardsInUse // 0)) in use"
         + (if .mode == "licensed-outside-rig" then " [installed outside this rig]" else "" end)
         + (if (.daysLeft != null and .daysLeft < 14) then " ⚠️  expires in \(.daysLeft) days" else "" end)
    end'
}
