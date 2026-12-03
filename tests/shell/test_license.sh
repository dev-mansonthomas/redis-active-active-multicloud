#!/usr/bin/env bash
# REC license: file rules, offline decoding, cluster state, installation (spec docs/specs/rec-license.md).
# Licenses are generated here with a THROW-AWAY key pair: no real license, no real key.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
echo "▶ rec license"

STUBS="$ROOT/tests/shell/stubs"
TMP="$(mktemp -d)"; INREPO="$ROOT/debug/test-license-$$"
trap 'rm -rf "$TMP" "$INREPO"' EXIT
mkdir -p "$INREPO"

# --- throw-away signing key + license factory ---------------------------------------------------
openssl genrsa -out "$TMP/priv.pem" 2048 2>/dev/null
openssl rsa -in "$TMP/priv.pem" -pubout -out "$TMP/pub.pem" 2>/dev/null
openssl genrsa -out "$TMP/other.pem" 2048 2>/dev/null
mklic() {  # mklic <outfile> '<json payload>' [private key]
  printf '%s' "$2" > "$TMP/payload"
  openssl rsautl -sign -inkey "${3:-$TMP/priv.pem}" -in "$TMP/payload" -out "$TMP/sig.bin" 2>/dev/null
  { echo "----- LICENSE START -----"; base64 < "$TMP/sig.bin" | fold -w 60; echo "----- LICENSE END -----"; } > "$1"
  chmod 600 "$1"
}
GOOD='{"owner":"Test DS-1","valid_from":"2026-11-01T00:00:00Z","valid_to":"2027-02-01T00:00:00Z","features":"v2,bigstore","f":"500","r":500,"shards_limit":1000,"cluster_name":"*"}'
EXPIRED='{"owner":"Scalian DS-a0OTl00000JuFJC","valid_from":"2026-04-29T00:00:00Z","valid_to":"2026-07-29T00:00:00Z","features":"v2,bigstore","f":"500","r":"500","shards_limit":"1000"}'
SOON='{"owner":"Test","valid_from":"2026-11-01T00:00:00Z","valid_to":"2026-12-10T00:00:00Z","shards_limit":10,"cluster_name":"*"}'
NAMED_A='{"owner":"Test","valid_from":"2026-11-01T00:00:00Z","valid_to":"2027-02-01T00:00:00Z","shards_limit":10,"cluster_name":"rec-a.rec.svc.cluster.local"}'
PARTIAL_GLOB='{"owner":"Test","valid_from":"2026-11-01T00:00:00Z","valid_to":"2027-02-01T00:00:00Z","shards_limit":10,"cluster_name":"*.example.com"}'
mklic "$TMP/good.lic" "$GOOD"
mklic "$TMP/expired.lic" "$EXPIRED"
mklic "$TMP/soon.lic" "$SOON"
mklic "$TMP/named-a.lic" "$NAMED_A"
mklic "$TMP/glob.lic" "$PARTIAL_GLOB"
mklic "$TMP/wrongkey.lic" "$GOOD" "$TMP/other.pem"

# run a lib function in a clean subshell: L <ENV=VAL...> -- <fn> <args>
L() {
  local -a envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
  ( export NS=rec REC_NAME1=rec-a REC_NAME2=rec-b CLUSTER1=cl-a CLUSTER2=cl-b RE_LICENSE_NOW=2026-12-02T12:00:00Z \
           PATH="$STUBS:$PATH" STUB_DIR="$TMP"
    unset RE_CLUSTERS RE_LICENSE_FILE1 RE_LICENSE_FILE2 RE_LICENSE_PUBKEY_FILE
    for e in ${envs[@]+"${envs[@]}"}; do export "${e?}"; done   # each e is NAME=value
    . "$ROOT/common/lib.sh"; "$@" )
}

# ---- smoke test with a REAL license and the REAL public key (never committed; skipped when not provided) -----
if [ -n "${RE_TEST_LICENSE_FILE:-}" ] && [ -n "${RE_TEST_PUBKEY_FILE:-}" ]; then
  OUT=$(L "RE_LICENSE_PUBKEY_FILE=$RE_TEST_PUBKEY_FILE" -- re_license_inspect "$RE_TEST_LICENSE_FILE" 2>/dev/null); rc=$?
  assert_rc $rc 0 "SMOKE: the real license decodes with the real public key"
  printf '%s' "$OUT" | jq -e '.expirationDate != null and .shardsLimit != null' >/dev/null 2>&1 \
    && ok "SMOKE: expiry and shard limit are present ($(printf '%s' "$OUT" | jq -r '"valid=\(.valid) until \(.expirationDate[0:10]) shards=\(.shardsLimit) cluster_name=\(.clusterName)"'))" \
    || bad "SMOKE: the decoded real license has no expirationDate/shardsLimit (field names changed?)"
else
  echo "  ⏭  smoke test with a real license skipped (set RE_TEST_LICENSE_FILE and RE_TEST_PUBKEY_FILE)"
fi

# ---- T0: the config documents the three variables ------------------------------------------------
for v in RE_LICENSE_FILE1 RE_LICENSE_FILE2 RE_LICENSE_PUBKEY_FILE; do
  grep -q "^$v=$" "$ROOT/config.example.sh" && ok "config.example.sh defines $v (empty)" || bad "config.example.sh lacks $v="
done
grep -q 'rec-a.rec.svc.cluster.local' "$ROOT/config.example.sh" && ok "...and says which FQDN to ask the license for" || bad "no FQDN hint in config.example.sh"

# ---- T1: the configured path ---------------------------------------------------------------------
assert_eq "$(L -- re_license_file 1)" "" "no variable: no license"
assert_eq "$(L RE_LICENSE_FILE1= -- re_license_file 1)" "" "empty variable: no license"
assert_eq "$(L RE_LICENSE_FILE2=/etc/x.lic -- re_license_file 2)" "/etc/x.lic" "cluster 2 reads RE_LICENSE_FILE2"
assert_eq "$(L HOME=/home/jdoe 'RE_LICENSE_FILE1=~/lic/a.txt' -- re_license_file 1)" "/home/jdoe/lic/a.txt" "~ is expanded"
assert_eq "$(L 'RE_LICENSE_FILE1=$HOME/a' -- re_license_file 1)" '$HOME/a' "\$VAR is not expanded"
ln -s "$INREPO" "$TMP/linkdir"
assert_eq "$(L -- re_license_resolve "$TMP/linkdir/../good.lic")" "$(cd -P "$ROOT/debug" && pwd -P)/good.lic" "resolve follows a symlinked directory before .."
ln -s "$INREPO/inside.lic" "$TMP/filelink"
assert_eq "$(L -- re_license_resolve "$TMP/filelink")" "$(cd -P "$INREPO" && pwd -P)/inside.lic" "resolve follows a symlink to a file"

# ---- T2: refusals that need no key ---------------------------------------------------------------
guard() { L "$@" 2>&1; }
out=$(guard "RE_LICENSE_FILE1=$TMP/good.lic" -- re_license_guard 1); rc=$?
assert_rc $rc 0 "a good file outside the repo passes (structure only, no key)"
assert_contains "$out" "decoding skipped" "...and says the decoding is skipped without a public key"
assert_not_contains "$out" "LICENSE START" "...and never prints the license"
cp "$TMP/good.lic" "$INREPO/in.lic"
out=$(guard "RE_LICENSE_FILE1=$INREPO/in.lic" -- re_license_guard 1); rc=$?
assert_rc $rc 2 "a file inside the repo is refused (2)"
assert_contains "$out" "RE_LICENSE_FILE1" "...naming the variable"
assert_contains "$out" "inside the project" "...and the reason"
ln -sf "$INREPO/in.lic" "$TMP/sneaky.lic"
guard "RE_LICENSE_FILE1=$TMP/sneaky.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "a symlink outside pointing inside the repo is refused (2)"
guard "RE_LICENSE_FILE1=$ROOT/debug/../debug/test-license-$$/in.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "a path with .. that enters the repo is refused (2)"
out=$(guard "RE_LICENSE_FILE1=lic/relative.txt" -- re_license_guard 1); assert_rc $? 2 "a relative path is refused (2)"
assert_contains "$out" "absolute" "...asking for an absolute path"
guard "RE_LICENSE_FILE1=$TMP/missing.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "a missing file is refused"
guard "RE_LICENSE_FILE1=$TMP" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "a directory is refused"
: > "$TMP/empty.lic"; chmod 600 "$TMP/empty.lic"
guard "RE_LICENSE_FILE1=$TMP/empty.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "an empty file is refused"
printf 'hello\n' > "$TMP/nomarker.lic"
out=$(guard "RE_LICENSE_FILE1=$TMP/nomarker.lic" -- re_license_guard 1); assert_rc $? 2 "a file without markers is refused"
assert_contains "$out" "does not look like" "...saying it is not a license"
printf -- '----- LICENSE START -----\nabc\n' > "$TMP/onemarker.lic"
guard "RE_LICENSE_FILE1=$TMP/onemarker.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "only one marker is refused"
cp "$TMP/good.lic" "$TMP/open.lic"; chmod 644 "$TMP/open.lic"
out=$(guard "RE_LICENSE_FILE1=$TMP/open.lic" -- re_license_guard 1); assert_rc $? 0 "a world-readable file only warns"
assert_contains "$out" "readable by others" "...with the warning"
guard "RE_LICENSE_FILE1=lic/bad" "RE_LICENSE_FILE2=$TMP/good.lic" RE_CLUSTERS=2 -- re_license_guard >/dev/null
assert_rc $? 0 "--single 2: an invalid RE_LICENSE_FILE1 is neither read nor checked"
guard "RE_LICENSE_FILE1=$TMP/good.lic" "RE_LICENSE_FILE2=$TMP/good.lic" -- re_license_guard >/dev/null
assert_rc $? 0 "the same file for both clusters is allowed"
out=$(guard -- re_license_guard 1 2); assert_rc $? 0 "no file configured: not an error"
assert_contains "$out" "trial mode (30 days, 4 shards)" "...it says the REC runs in trial mode"

# ---- T3: offline decoding -------------------------------------------------------------------------
KEY="RE_LICENSE_PUBKEY_FILE=$TMP/pub.pem"
insp() { L "$KEY" "$@"; }
j() { printf '%s' "$OUT" | jq -r "$1"; }
OUT=$(insp -- re_license_inspect "$TMP/good.lic"); rc=$?
assert_rc $rc 0 "inspect: a valid license decodes"
assert_eq "$(j .source)" "file" "source: file"
assert_eq "$(j .valid)" "true" "valid"
assert_eq "$(j .expirationDate)" "2027-02-01T00:00:00Z" "valid_to -> expirationDate"
assert_eq "$(j .activationDate)" "2026-11-01T00:00:00Z" "valid_from -> activationDate"
assert_eq "$(j .daysLeft)" "60" "daysLeft from the fixed clock (2026-12-02 -> 2027-02-01)"
assert_eq "$(j .shardsLimit)" "1000" "shards_limit (number)"
assert_eq "$(j .ramShardsLimit)" "500" "r -> ramShardsLimit (number)"
assert_eq "$(j .flashShardsLimit)" "500" "f -> flashShardsLimit (string \"500\" accepted)"
assert_eq "$(j '.features|join(",")')" "v2,bigstore" "features split on commas"
assert_eq "$(j .owner)" "Test DS-1" "owner"
assert_eq "$(j .clusterName)" "*" "cluster_name"
assert_not_contains "$OUT" "LICENSE START" "the output never holds the license text"
OUT=$(insp -- re_license_inspect "$TMP/expired.lic"); assert_rc $? 0 "an expired license still decodes"
assert_eq "$(j .valid)" "false" "expired: valid=false"
assert_eq "$(j .shardsLimit)" "1000" "expired sample: 1000 shards"
assert_eq "$(j .ramShardsLimit)/$(j .flashShardsLimit)" "500/500" "expired sample: RAM 500 / flash 500"
assert_eq "$(j .clusterName)" "null" "expired sample: no cluster_name -> null"
assert_eq "$(j '.features|length')" "2" "expired sample: 2 features"
insp -- re_license_inspect "$TMP/wrongkey.lic" >/dev/null 2>&1; assert_rc $? 1 "signed with another key: exit 1"
sed 's/^\(.\{10\}\)./\1A/' "$TMP/good.lic" > "$TMP/tampered.lic"
insp -- re_license_inspect "$TMP/tampered.lic" >/dev/null 2>&1; assert_rc $? 1 "tampered text: exit 1"
printf -- '----- LICENSE START -----\nbm90IGEgbGljZW5zZQ==\n----- LICENSE END -----\n' > "$TMP/garbage.lic"
insp -- re_license_inspect "$TMP/garbage.lic" >/dev/null 2>&1; assert_rc $? 1 "base64 of garbage: exit 1"
L -- re_license_inspect "$TMP/good.lic" >/dev/null 2>&1; assert_rc $? 3 "no public key: exit 3 (decoding skipped)"
L "RE_LICENSE_PUBKEY_FILE=$TMP/nokey.pem" -- re_license_inspect "$TMP/good.lic" >/dev/null 2>&1; assert_rc $? 2 "public key file missing: exit 2"
printf 'not a key\n' > "$TMP/notpem.pem"
L "RE_LICENSE_PUBKEY_FILE=$TMP/notpem.pem" -- re_license_inspect "$TMP/good.lic" >/dev/null 2>&1; assert_rc $? 2 "public key is not a PEM public key: exit 2"
assert_eq "$(ls "$TMP"/tmp.* 2>/dev/null | wc -l | tr -d ' ')" "0" "no temporary decoding files are left behind"

# cluster name rule
nm() { L -- re_license_name_matches "$1" "$2"; }
nm "" rec-a.rec.svc.cluster.local; assert_rc $? 0 "no cluster_name: not bound"
nm "*" rec-a.rec.svc.cluster.local; assert_rc $? 0 "* matches any FQDN"
nm rec-a.rec.svc.cluster.local rec-a.rec.svc.cluster.local; assert_rc $? 0 "exact FQDN matches"
nm rec-b.rec.svc.cluster.local rec-a.rec.svc.cluster.local; assert_rc $? 1 "another FQDN does not match"
nm '*.example.com' rec-a.example.com; assert_rc $? 1 "*.example.com is NOT a pattern: exact string only"

# ---- T4: the guard with a key ----------------------------------------------------------------------
out=$(guard "$KEY" "RE_LICENSE_FILE1=$TMP/good.lic" -- re_license_guard 1); rc=$?
assert_rc $rc 0 "key + valid license: passes"
assert_contains "$out" "🎫 rec-a: ✅ license valid until 2027-02-01" "...and reports the expiry with the same icon as step 05"
assert_contains "$out" "1000 shards" "...and the shard limit"
assert_not_contains "$out" "decoding skipped" "...no 'skipped' notice when a key is set"
out=$(guard "$KEY" "RE_LICENSE_FILE1=$TMP/expired.lic" -- re_license_guard 1); rc=$?
assert_rc $rc 2 "expired license: refused before any deployment (2)"
assert_contains "$out" "🎫 rec-a: ❌ license expired on 2026-07-29" "...with the date and the ❌ icon"
assert_contains "$out" "empty" "...and the way out (empty variable = trial mode)"
out=$(guard "$KEY" "RE_LICENSE_FILE1=$TMP/wrongkey.lic" -- re_license_guard 1); rc=$?
assert_rc $rc 2 "signature does not verify: refused (2)"
assert_contains "$out" "not a valid Redis Enterprise license" "...saying so"
out=$(guard "$KEY" "RE_LICENSE_FILE1=$TMP/named-a.lic" -- re_license_guard 1); assert_rc $? 0 "license named for rec-a: accepted for cluster 1"
out=$(guard "$KEY" "RE_LICENSE_FILE2=$TMP/named-a.lic" -- re_license_guard 2); rc=$?
assert_rc $rc 2 "license named for rec-a: refused for cluster 2"
assert_contains "$out" "rec-b.rec.svc.cluster.local" "...naming the FQDN it should have"
assert_contains "$out" "rec-a.rec.svc.cluster.local" "...and the one the license has"
guard "$KEY" "RE_LICENSE_FILE1=$TMP/glob.lic" -- re_license_guard 1 >/dev/null; assert_rc $? 2 "*.example.com is refused (exact string, no pattern)"
out=$(guard "$KEY" "RE_LICENSE_FILE1=$TMP/soon.lic" -- re_license_guard 1); assert_rc $? 0 "license expiring soon: passes"
assert_contains "$out" "expires in 7 days" "...with a warning"
guard "RE_LICENSE_PUBKEY_FILE=$TMP/notpem.pem" "RE_LICENSE_FILE1=$TMP/good.lic" -- re_license_guard 1 >/dev/null
assert_rc $? 2 "a public key variable that is not a PEM key is a configuration mistake (2)"
guard "RE_LICENSE_PUBKEY_FILE=$TMP/nokey.pem" -- re_license_guard 1 >/dev/null
assert_rc $? 2 "a public key variable pointing nowhere is refused even with no license (2)"
guard "$KEY" "RE_LICENSE_FILE1=$TMP/good.lic" "RE_LICENSE_FILE2=$TMP/expired.lic" RE_CLUSTERS=1 -- re_license_guard >/dev/null
assert_rc $? 0 "--single 1: the expired file of cluster 2 is not looked at"

# ---- T6/T7: the state of the cluster, REST side ----------------------------------------------------
LICENSED_JSON='{"license":"SECRET-LICENSE-TEXT","key":"SECRET-LICENSE-TEXT","expired":false,"activation_date":"2026-11-01T00:00:00Z","expiration_date":"2027-02-01T00:00:00Z","shards_limit":1000,"ram_shards_limit":500,"flash_shards_limit":500,"ram_shards_in_use":3,"flash_shards_in_use":1,"features":["bigstore"],"owner":"Test","cluster_name":"*"}'
TRIAL_JSON='{"license":"SECRET-LICENSE-TEXT","key":"SECRET-LICENSE-TEXT","expired":false,"activation_date":"2026-12-01T00:00:00Z","expiration_date":"2026-12-31T00:00:00Z","shards_limit":4,"ram_shards_limit":4,"flash_shards_limit":0,"ram_shards_in_use":0,"flash_shards_in_use":0,"features":["bigstore"],"owner":"Redis","cluster_name":"rec-a.rec.svc.cluster.local"}'
EXPIRED_JSON='{"license":"SECRET-LICENSE-TEXT","expired":true,"activation_date":"2026-04-29T00:00:00Z","expiration_date":"2026-07-29T00:00:00Z","shards_limit":1000,"ram_shards_limit":500,"flash_shards_limit":500,"ram_shards_in_use":0,"flash_shards_in_use":0}'
st() { L "$@"; }
OUT=$(st "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$LICENSED_JSON" -- re_license_status 1 2>"$TMP/err"); rc=$?
assert_rc $rc 0 "status: exit 0"
assert_eq "$(j .reachable)" "true" "status: reachable"
assert_eq "$(j .configured)" "true" "status: configured (a file is set)"
assert_eq "$(j .mode)" "licensed" "status: mode licensed"
assert_eq "$(j .valid)" "true" "status: valid"
assert_eq "$(j .shardsLimit)" "1000" "status: shardsLimit"
assert_eq "$(j .ramShardsInUse)/$(j .flashShardsInUse)" "3/1" "status: shards in use"
assert_eq "$(j .daysLeft)" "60" "status: daysLeft"
assert_eq "$(j '.features|join(",")')" "bigstore" "status: features"
assert_eq "$(j .source)" "cluster" "status: source cluster"
assert_not_contains "$OUT$(cat "$TMP/err")" "SECRET-LICENSE-TEXT" "status: the license text from the REST answer appears NOWHERE"
assert_eq "$(printf '%s' "$OUT" | jq 'has("license") or has("key")')" "false" "status: no license/key field"
grep -q 'SECRET-LICENSE-TEXT' "$TMP/calls.log" 2>/dev/null && bad "the license text reached the call log" || ok "the call log (argv) holds no license text"
OUT=$(st "STUB_LICENSE_BODY=$TRIAL_JSON" -- re_license_status 1); assert_eq "$(j .mode)" "trial" "not configured and 4 shards: trial"
assert_eq "$(j .configured)" "false" "...configured false"
OUT=$(st "STUB_LICENSE_BODY=$LICENSED_JSON" -- re_license_status 1); assert_eq "$(j .mode)" "licensed-outside-rig" "not configured but 1000 shards: licensed outside the rig (key pasted in the UI)"
OUT=$(st "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$EXPIRED_JSON" -- re_license_status 1); assert_eq "$(j .valid)" "false" "cluster says expired: valid=false"
assert_eq "$(j .expired)" "true" "...expired=true"
OUT=$(st STUB_LICENSE_404=1 -- re_license_status 1); assert_eq "$(j .installed)" "false" "404: installed=false"
assert_eq "$(j .valid)" "false" "404: valid=false"
OUT=$(st STUB_UNREACHABLE=cl-a -- re_license_status 1); assert_eq "$(j .reachable)" "false" "cluster does not answer: reachable=false"

# human lines
sm() { L "$@" 2>&1; }
out=$(sm "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$LICENSED_JSON" -- re_license_summary 1)
assert_contains "$out" "🎫 rec-a: ✅ license valid until 2027-02-01" "summary: ✅ valid line"
assert_contains "$out" "1000 shards (RAM 500, flash 500), 4 in use" "summary: shards and usage"
out=$(sm "STUB_LICENSE_BODY=$TRIAL_JSON" -- re_license_summary 1)
assert_contains "$out" "🎫 rec-a: ✅ trial mode" "summary: ✅ trial wording"
assert_contains "$out" "4 shards" "...with the shards the cluster reports"
assert_contains "$out" "no license file configured" "...and why"
# a file is configured but the cluster still reports the trial: not installed yet (the state seen BEFORE the first deploy with a license)
OUT=$(st "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$TRIAL_JSON" -- re_license_status 1); assert_eq "$(j .mode)" "trial" "configured but the cluster reports 4 shards: mode trial (not installed yet)"
out=$(sm "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$TRIAL_JSON" -- re_license_summary 1)
assert_contains "$out" "⚠️  TRIAL mode — a license file is configured but not installed yet" "summary: warns that the configured file is not installed"
assert_not_contains "$out" "RAM ?" "summary: no '?' placeholders for limits the cluster does not report"
out=$(sm "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$EXPIRED_JSON" -- re_license_summary 1)
assert_contains "$out" "❌ license EXPIRED on 2026-07-29" "summary: expired line"
out=$(sm STUB_UNREACHABLE=cl-a -- re_license_summary 1); assert_contains "$out" "unknown" "summary: unreachable"
out=$(sm STUB_LICENSE_404=1 -- re_license_summary 1); assert_contains "$out" "no license installed" "summary: 404"
SOON_JSON='{"license":"x","expired":false,"activation_date":"2026-11-01T00:00:00Z","expiration_date":"2026-12-10T00:00:00Z","shards_limit":10,"ram_shards_limit":10,"flash_shards_limit":0,"ram_shards_in_use":0,"flash_shards_in_use":0}'
out=$(sm "RE_LICENSE_FILE1=$TMP/good.lic" "STUB_LICENSE_BODY=$SOON_JSON" -- re_license_summary 1); assert_contains "$out" "expires in 7 days" "summary: warns under 14 days"

# ---- T8: installation into the REC -----------------------------------------------------------------
rm -f "$TMP/calls.log"
L "RE_LICENSE_FILE1=$TMP/good.lic" -- re_license_apply cl-a rec-a "$TMP/good.lic" >/dev/null 2>&1; assert_rc $? 0 "apply: exit 0"
assert_contains "$(cat "$TMP/calls.log")" "create secret generic rec-a-license --from-file=license=$TMP/good.lic" "apply: Secret rec-a-license from the file, key 'license'"
assert_contains "$(cat "$TMP/calls.log")" "apply --server-side" "apply: server-side (no last-applied copy of the text)"
grep -q 'LICENSE START\|SECRET' "$TMP/calls.log" && bad "license text in argv" || ok "apply: the text is never in argv"
assert_eq "$(L "RE_LICENSE_FILE1=$TMP/good.lic" -- re_license_rec_line 1)" "licenseSecretName: rec-a-license" "REC line with a license"
assert_eq "$(L -- re_license_rec_line 1)" "" "REC line without a license: nothing"
tpl=$(cd "$ROOT" && L "RE_LICENSE_FILE1=$TMP/good.lic" DNS_ZONE=z.example RE_NODES=3 RE_CPU=4000m RE_MEMORY=16Gi AA_DB_NAME=aadb AA_DB_MEMORY=200MB AA_DB_SHARDS=1 -- bash -c '. '"$ROOT"'/common/lib.sh; re_render rec.yaml "'"$TMP"'/rec.yaml" "REC_NAME=rec-a" "LICENSE_LINE=$(re_license_rec_line 1)" && grep -c licenseSecretName "'"$TMP"'/rec.yaml"' 2>&1 | tail -1)
assert_eq "$tpl" "1" "rec.yaml rendered with the license line"
tpl=$(cd "$ROOT" && L DNS_ZONE=z.example RE_NODES=3 RE_CPU=4000m RE_MEMORY=16Gi AA_DB_NAME=aadb AA_DB_MEMORY=200MB AA_DB_SHARDS=1 -- bash -c '. '"$ROOT"'/common/lib.sh; re_render rec.yaml "'"$TMP"'/rec2.yaml" "REC_NAME=rec-a" "LICENSE_LINE=$(re_license_rec_line 1)"; grep -c licenseSecretName "'"$TMP"'/rec2.yaml"' 2>&1 | tail -1)
assert_eq "$tpl" "0" "rec.yaml rendered without license: no licenseSecretName"
# order inside step 02a: the Secret exists before the REC is applied
a=$(grep -n 're_license_apply' "$ROOT/scripts/02a-setup-cluster.sh" | head -1 | cut -d: -f1)
b=$(grep -n 'apply -n "\$NS" -f "\$YAML_DIR/rec-' "$ROOT/scripts/02a-setup-cluster.sh" | head -1 | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && ok "02a applies the license Secret before the REC" || bad "02a does not apply the license before the REC (apply line ${a:-none}, REC line ${b:-none})"

finish
