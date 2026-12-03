# REC license installation and status

Status: **implemented 2026-12-02** (code, tests and docs; the real-cluster run on GCP is still to do, see "Test plan"). ADR 0016.
Related: `docs/specs/redis-enterprise-bootstrap.md` (step 02a), `docs/specs/chaos-webui.md` (console unaffected), `docs/single-cluster.md` §7 (JSON contract), README §1.4 (today the license is pasted by hand in the Cluster Manager).

## Purpose

Today nothing in the pipeline installs a Redis Enterprise license: every REC starts in **trial mode** (30 days, 4 shards,
master and replica shards counted) until someone pastes a key in each Cluster Manager UI. This feature lets `config.sh` name a
license **file kept outside the project**, **checks it before anything is deployed** (expired file or wrong cluster name = refusal), installs it on the REC
during deploy (a Kubernetes Secret referenced by the REC), and **reports the license state** (valid or not, expiry, shard limits, shards in use) in the deploy output, in `05-get-cluster-info.sh`
and in `cluster-info-json.sh`, without ever printing, logging or storing the license text. Without a file the rig says plainly
that the REC runs in trial mode.

## Facts this spec relies on (checked in the Redis docs, 2026-12-02)

- Kubernetes: the license is a Secret with the key **`license`**, referenced by **`spec.licenseSecretName`** of the REC. `spec.license` (inline) is the alternative; they are **mutually exclusive**. The operator reads Secret updates immediately and propagates them to the cluster.
- A license text looks like `----- LICENSE START -----` … `----- LICENSE END -----`. It is **signed**; Redis' internal page `license.html` decodes it **in the browser with a public key**, so it can be decoded and verified **offline** (the algorithm is in that page, which the agent cannot read from the VM: see "Decoding"). The **cluster** also validates it, and `GET /v1/license` (REST, port 9443) returns the decoded facts: `expired`, `activation_date`, `expiration_date`, `shards_limit`, `ram_shards_limit`, `flash_shards_limit`, `ram_shards_in_use`, `flash_shards_in_use`, `features`, `owner`, `cluster_name`, and also the license text itself (`license`, `key`): **those two fields must be dropped immediately**. `404` = no license installed.
- Trial mode: all features, **30 days, 4 shards**, generated at cluster creation when no license is given. After a key is installed, **the cluster cannot go back to trial mode**.
- A license is valid for **one cluster only**; two RECs need two licenses. **Exception (confirmed on a real internal license, 2026-12-03):** internal evaluation licenses carry **no `cluster_name`** (the Cluster Manager shows "Cluster name: N/A"; the owner also expects `*` to mean any domain), so `RE_LICENSE_FILE1` and `RE_LICENSE_FILE2` may point to the **same file**. Otherwise the license names one cluster FQDN and each REC needs its own file.
- `kubectl get rec` already exposes `LICENSE STATE` and `LICENSE EXPIRATION DATE` (operator status): a cheap validity check that needs no REST call.
- The Kubernetes docs say to build the license request with the REC FQDN `<rec>.<namespace>.svc.cluster.local` (here `rec-a.rec.svc.cluster.local`). The license carries a cluster name (`cluster_name` in the REST answer): an exact FQDN, or the single character `*` (any domain), or **absent** (internal licenses: not bound to a name).

## Decoding (offline, before any deployment)

The deploy must know, **before touching the cloud**, whether the file is usable. The algorithm is the one of Redis' internal `license.html`
(read 2026-12-02), reproduced with `openssl` only (no node, no Python, no new dependency):

1. strip `----- LICENSE START -----`, `----- LICENSE END -----` and every whitespace;
2. base64-decode: the result is the raw RSA block (256 bytes for the 2048-bit key);
3. **RSA public-key operation, PKCS#1 v1.5 block type 1** (a signature that carries its payload; the page calls forge's `rsa.decrypt(…, publicKey, true)`);
4. the recovered bytes are a **JSON object**; the page prints every `key: value` pair.

```bash
sed -e 's/----- LICENSE START -----//' -e 's/----- LICENSE END -----//' "$file" | tr -d '[:space:]' | re_b64_decode > "$tmp/blob"
openssl pkeyutl -verifyrecover -pubin -inkey "$pubkey" -in "$tmp/blob"      # JSON on stdout; exit 1 = wrong key / tampered / garbage
```

Checked on 2026-12-02 with OpenSSL 3.0.13 and a throw-away key pair: the JSON is recovered; a different public key, random bytes or a truncated
block exit 1. **Consequences:** the payload cannot exceed 245 bytes (RSA-2048 with v1.5 padding); a block that does not verify is "not a valid Redis Enterprise
license"; `re_license_inspect` never keeps the blob or the JSON on disk (temporary files in a `mktemp -d` removed by a `trap`, mode 600).

- **Public key: supplied by the user, never committed.** `RE_LICENSE_PUBKEY_FILE` in `config.sh` names a PEM file (the key of the page; it is public by design and every Redis Enterprise node uses it to verify a license, but the page is internal, so this repository does not carry it). **Empty = the offline checks are skipped**: no signature, expiry or cluster-name verification before the deploy; the run prints `license decoding skipped: RE_LICENSE_PUBKEY_FILE is not set (structure check only)`, still applies the structure check (markers) and installs the file; the cluster's own verdict is read after install and is **non-blocking**. Set but unreadable, or not a PEM public key, = a configuration mistake: exit 2.
- **macOS.** The host's `/usr/bin/openssl` is LibreSSL: `pkeyutl -verifyrecover` must be checked there (fallback: `openssl rsautl -verify -pubin`, deprecated in OpenSSL 3 but still present); Homebrew's `openssl` is used when it is first in `PATH`. To be verified on the host during implementation.
- **Fields of the decoded JSON** (real sample, an expired temporary license, 2026-12-02; the page prints them all as text). Mapping used by `re_license_inspect`:

  | Decoded key | Example | Meaning | Whitelisted field |
  |---|---|---|---|
  | `owner` | `Scalian DS-a0OTl00000JuFJC` | customer / opportunity | `owner` |
  | `valid_from` | `2026-04-29T00:00:00Z` | activation | `activationDate` |
  | `valid_to` | `2026-07-29T00:00:00Z` | expiration | `expirationDate` (`daysLeft`, `valid` derive from it) |
  | `features` | `v2,bigstore` | comma-separated list | `features` (array) |
  | `r` | `500` | RAM shards limit | `ramShardsLimit` |
  | `f` | `500` | flash shards limit (Redis Flex / Auto Tiering) | `flashShardsLimit` |
  | `shards_limit` | `1000` | total shards limit | `shardsLimit` |
  | `cluster_name` | *(absent in this sample)* | cluster FQDN or wildcard the key is bound to | `clusterName` |

  Numbers may arrive as JSON numbers or strings: both are accepted. Dates are ISO 8601 UTC (`…Z`). The REST answer of the cluster uses **other names** for the same facts (`activation_date`, `expiration_date`, `ram_shards_limit`, `flash_shards_limit`, `shards_limit`, `cluster_name`): `re_license_status` maps those, so both produce the same object.
- **`cluster_name`:** absent or empty = the license is not bound to a cluster name (the temporary sample above): no name check, `clusterName: null`. `"*"` (the single character) = valid for **every domain**: always matches. Anything else = an **exact FQDN**, compared with `<rec>.<NS>.svc.cluster.local`; no other pattern syntax is recognized (a value such as `*.example.com` is treated as an exact string and will not match: the run is refused with both strings shown).
- Unknown keys are ignored; a missing `valid_to` is "cannot tell": warning, not a refusal.

`re_license_inspect` prints the same whitelisted object as `re_license_status` (below) with `"source": "file"`, never the text.

Fallback if the key or the mapping turns out unusable: structure check only (markers) before the deploy, and the cluster's own verdict after
(`re_license_status`, non-blocking).

## User stories / acceptance criteria

- As an SA, I set the path of my license file in `config.sh` so that every REC the rig builds is licensed without touching the UI.
- As an SA, I am stopped before any cloud call if the license file sits inside the project, so that a license never ends up in git.
- As an SA without a license, I am told the REC runs in trial mode (30 days, 4 shards), so that nothing surprises me mid-demo.
- As a consumer program (RDI project), I read the license state from the JSON so that I know how many shards I can create.

Acceptance criteria (each is covered by a test, see the test plan):

- [ ] Given `RE_LICENSE_FILE1` is unset or empty, when `re_license_file 1` runs, then it returns "no license" and the deploy output says `trial mode (30 days, 4 shards)`; nothing else changes (no Secret, no `licenseSecretName` in the rendered REC).
- [ ] Given a file at an absolute path (or `~/…`) outside the repository, when the deploy runs, then a Secret `<rec>-license` with the key `license` exists in the REC namespace **before** the REC is applied, and the rendered REC contains `licenseSecretName: <rec>-license` and no inline `license:`.
- [ ] Given the path resolves (after `..` and symlinks) to a location **inside `$REPO_ROOT`**, when `gcp-deploy.sh` (any mode except `--destroy`) or step 02a starts, then it exits **2** before any cloud or cluster call, naming the variable and the resolved path.
- [ ] **(decode)** Given `RE_LICENSE_PUBKEY_FILE` is set and a license whose `expirationDate` is in the past, when the deploy starts (any mode except `--destroy`), then it exits **2 before any cloud call** with `license for cluster N expired on <date>: provide a new file, or set RE_LICENSE_FILEN to empty to run in trial mode`. The same check runs at `--plan-only`.
- [ ] Given `RE_LICENSE_PUBKEY_FILE` is empty, when the deploy starts with a license file that passes the structure check, then the deploy goes on, prints `license decoding skipped`, installs the file, and **no** expiry/name/signature refusal can happen offline; the status after install comes from the cluster and never blocks.
- [ ] Given `RE_LICENSE_PUBKEY_FILE` points to a missing or non-PEM file, then exit **2** (configuration mistake), whatever the license.
- [ ] **(decode)** Given the sample license (`valid_to` 2026-07-29), when inspected on 2026-12-02, then the output is `valid: false`, `expirationDate: "2026-07-29T00:00:00Z"`, `shardsLimit: 1000`, `ramShardsLimit: 500`, `flashShardsLimit: 500`, `features: ["v2", "bigstore"]`, `clusterName: null`, and the run exits 2 (expired). (The test builds an equivalent license signed with a throw-away key; the real file is not committed.)
- [ ] **(decode)** Given a license whose signature does not verify, then exit 2 "not a valid Redis Enterprise license".
- [ ] **(decode)** Given a license whose cluster name is present and is neither the exact FQDN of that REC (`<rec>.<NS>.svc.cluster.local`) nor `*`, then exit 2 naming both strings. `"*"` always matches; an absent `cluster_name` is not checked.
- [ ] Given a relative path, a missing file, an unreadable file, an empty file, or a file without both `----- LICENSE START -----` and `----- LICENSE END -----` markers, then the run exits **2** before any cloud call, with one message per cause.
- [ ] Given the file is group- or world-readable, then a warning is printed (not fatal).
- [ ] Given `--single 2`, then only `RE_LICENSE_FILE2` is used and `RE_LICENSE_FILE1` is neither read nor checked.
- [ ] Given two clusters and only one file configured, then the unlicensed cluster is reported as trial and the run goes on (a warning says that each cluster needs a license, or a wildcard one).
- [ ] Given `RE_LICENSE_FILE1` and `RE_LICENSE_FILE2` point to the **same file**, then both RECs are licensed from it with no warning (wildcard license), provided its cluster name matches both FQDNs.
- [ ] Given a deployed REC, when `re_license_status` runs, then it returns only the whitelisted fields (below) and **never** the strings `license` or `key` of the REST answer.
- [ ] Given the **cluster** reports `expired: true` or an `expiration_date` in the past after install (a case the pre-check should have refused: clock skew, a key pasted in the UI), then the status is `valid: false` and the deploy summary, step 05 and the JSON all say so; the deploy exit code is **unchanged** (safety net, warning).
- [ ] Given `expiration_date` within 14 days, then a "expires in N days" warning is printed (before the deploy for a file, after it for the cluster).
- [ ] Given no file is configured, then the status says `mode: "trial"` and the expected limits (30 days from `activation_date`, 4 shards) come from what the cluster reports, not from constants.
- [ ] Given the license text, when any script runs, then it appears in no log under `debug/`, no file under `yaml/`, no stdout/stderr line, no `chaos` event, no `argv` of a process we start.
- [ ] `cluster-info-json.sh` exposes `rec.license` (shape below); `schemaVersion` stays 1 (additive field).

## Inputs & outputs

### Configuration (`config.example.sh`, shared by the three clouds)

```bash
# Redis Enterprise license FILES, one per cluster (a license is valid for ONE cluster).
# Absolute path or ~/..., OUTSIDE this repository (the run is refused otherwise).
# Empty = trial mode (30 days, 4 shards). The FQDN to put in the license request:
#   rec-a.rec.svc.cluster.local  (cluster 1)   rec-b.rec.svc.cluster.local  (cluster 2)
RE_LICENSE_FILE1=
RE_LICENSE_FILE2=

# Redis license PUBLIC key (PEM), to decode and check the files above BEFORE deploying (signature, expiry, cluster name).
# Not in the repository: ask Redis for it. Empty = those checks are skipped (the cluster still validates the key).
RE_LICENSE_PUBKEY_FILE=
```

### Functions (`common/lib.sh`)

| Function | Contract |
|---|---|
| `re_license_file <i>` | prints the configured path of cluster `<i>` after `~` expansion, nothing if empty. Exit 0. |
| `re_license_guard [<i>…]` | validates the file of each selected cluster (default: `re_selected_indexes`): path rules, structure, and, when `RE_LICENSE_PUBKEY_FILE` is set, `re_license_inspect` (signature, expiry, cluster name). Exit 0 ok / no license; exit 2 on any refusal; one line per problem on stderr. Pure local: no network, no cloud, no kubectl. |
| `re_license_inspect <file>` | offline decode (see "Decoding"): the whitelisted object on stdout with `"source": "file"`; exit 1 if the signature does not verify; exit 3 if decoding is skipped (no public key). Never prints the text. |
| `re_license_resolve <path>` | canonical path (symlinks and `..` resolved, portable to macOS: `cd -P`, no GNU `realpath` dependency). |
| `re_license_apply <ctx> <rec> <file>` | creates/updates Secret `<rec>-license` (`kubectl create secret generic … --from-file=license=<file> --dry-run=client -o yaml \| kubectl apply -f -`): the text goes through a file read and a pipe, never `argv`, never a log. |
| `re_license_status <i>` | one JSON object on stdout (below) or `{"reachable": false}`; reads `GET /v1/license` inside `<rec>-0` with `curl -K -` (credentials on stdin, as `re_disable_client_auth`) and filters with `jq` **in the same pipeline**. |
| `re_license_summary <i>` | one human line from `re_license_status` (used by deploy summary and step 05). |

### Template

`templates/rec.yaml` gets a token line, replaced by `licenseSecretName: <rec>-license` when a file is configured and by nothing otherwise (same `sed` mechanism as the other tokens; the token must not be a prefix of another).

### Status object (`re_license_status`, also `rec.license` in `cluster-info-json.sh`)

```json
{
  "reachable": true,
  "configured": true,
  "mode": "licensed",
  "valid": true,
  "expired": false,
  "activationDate": "2026-01-01T00:00:00Z",
  "expirationDate": "2027-01-31T00:00:00Z",
  "daysLeft": 63,
  "shardsLimit": 400,
  "ramShardsLimit": 300,
  "flashShardsLimit": 100,
  "ramShardsInUse": 0,
  "flashShardsInUse": 0,
  "features": ["bigstore"],
  "owner": "Redis",
  "clusterName": "rec-a.rec.svc.cluster.local"
}
```

- `configured`: a file is configured for this cluster in `config.sh`.
- `mode`: `"licensed"` when `configured`; `"trial"` when not configured **and** `shardsLimit <= 4`; `"licensed-outside-rig"` when not configured and the cluster reports more (a key pasted in the UI); `null` if unreachable.
- `valid`: `expired == false` and `expirationDate` in the future; `null` if unreachable.
- Never present: `license`, `key`. Unknown or missing REST fields are `null`.

### Human output

```
🎫 rec-a: ✅ license valid until 2027-01-31 (63 days) — 400 shards (RAM 300, flash 100), 0 in use
🎫 rec-b: ✅ trial mode — no license file configured — expires 2026-12-30 (28 days), 4 shards, 0 in use
🎫 rec-a: ⚠️  TRIAL mode — a license file is configured but not installed yet (run the deploy again) — …
🎫 rec-a: ❌ license EXPIRED on 2026-11-01 — destroy and rebuild with a new file (or none, for trial mode)
```

The file checks done **before** the deploy (`--plan-only` included) use the same `🎫 <rec>: ✅|❌|⚠️|ℹ️` lines. `mode` comes from the cluster: `trial` when it reports ≤ 4 shards, even if a file is configured (then the file is not installed yet).

Printed by: the preflight (file check, before the cloud), step 02a (live status once the REC is `Running`, in `debug/02a-setup-<rec>-*.log`), and step 05, which `create-all.sh` runs at the end of every deploy (live status).

## Behavior & edge cases

Happy path (file configured, outside the repo): preflight checks the file (`re_license_guard`) and prints `license file: OK (<basename>, not shown)` · step 02a, after the namespace exists and **before** applying the REC: `re_license_apply`, render `licenseSecretName` · REC reaches `Running` · `re_license_status` is read once the REC is `Running` and printed · the deploy summary repeats it.

| Case | Behavior |
|---|---|
| No file configured | trial wording; no Secret; no `licenseSecretName` |
| Relative path | exit 2 "use an absolute path or ~/…" (a relative path depends on the current directory) |
| `~` | expanded; `$VAR` and globs are not |
| Inside the repo (also via symlink, `..`, or `.`-prefixed/gitignored folders such as `debug/` or `yaml/`) | exit 2, before any cloud call; names the variable and the resolved path |
| File missing / not a regular file / unreadable / empty | exit 2 |
| No `----- LICENSE START -----` / `----- LICENSE END -----` | exit 2 "does not look like a Redis Enterprise license" (structure only: the signature cannot be verified offline) |
| Group/world-readable | warning, continue |
| `--destroy` | the license is not checked (a teardown must never be blocked by it) |
| `--plan-only` | the guard runs (a wrong path should be found at plan time); nothing is installed |
| `--single N` | only cluster `N` is checked and installed |
| Two clusters, one file | the other cluster is trial; warning "each cluster needs its own license" |
| Same file configured for both clusters | allowed (wildcard license); refused only if its cluster name does not match both FQDNs |
| Expired license file | **blocking**, before the deploy (exit 2): the user provides a new file or empties the variable (trial mode) |
| REC still rejects the key (should have been caught offline) | not fatal: status shows `valid: false` / error, `❌` line in summary and step 05. The demo lives hours: destroy and rebuild with a new file or none |
| Expired license | `valid: false`, `❌`; exit code of the deploy unchanged |
| < 14 days left | warning line |
| Cluster unreachable when reporting | `reachable: false`, line `license: unknown (cluster does not answer)` |
| `GET /v1/license` → 404 | `mode: null`, `valid: false`, line says "no license installed" |
| Changing or dropping the license of a deployed cluster | not handled: the demo is disposable, `--destroy` then deploy again with the new file (or none). Re-running step 02a updates the Secret, but that is not promised. |
| Secret already exists with other content | replaced (`kubectl apply`); the file is the source of truth |

Security rules (all testable): the license text is read only by `kubectl --from-file` and by the cluster; `re_license_status` never echoes the raw REST answer; the REST call's credentials go through stdin; no `set -x`; failures print the command's **name**, never its output.

## Added after the first real read (2026-12-03)

- Step 05, `cluster-info-json.sh` and `webui.sh` stop with the login hint (`gcloud auth login …`, `re_require_cloud_login`) when the cloud login has lapsed, instead of reporting an unrelated "secret not found".
- `mode` follows the cluster (≤ 4 shards = `trial`); a configured file seen on a trial cluster is shown as "not installed yet".
- `providers/gcp/get-credentials.sh` retries a transient GKE 503.

## Out of scope

- Obtaining or renewing a license; the pasted-in-the-UI flow (still works, reported as `licensed-outside-rig`).
- Returning a cluster to trial mode (Redis does not allow it; here the cluster is rebuilt).
- Reverse-engineering anything beyond what `license.html` does: the decoder reproduces that page, no more.
- Per-database shard accounting, alerts, or enforcing limits before creating a database.
- A secret manager (Vault, GCP Secret Manager) as the license source.
- Changing the console / chaos events: the license state does not go to the chaos console.
- AWS/Azure validation: the code lives in the shared step 02a and the shared `lib.sh`, but only GCP is exercised.

## Test plan

Shell tests with stubbed `kubectl` / `tofu` (`tests/shell/`, run by `./tests/run.sh`), no cloud:

- `test_license.sh` (unit, `common/lib.sh`):
  - **(decode)** `re_license_inspect` against **generated test licenses** signed with a throw-away key pair (the test swaps the public key through a variable): valid, expired, tampered text, wrong cluster name, wildcard name matching, same file for two RECs; the real public key and a real file are only exercised by one smoke test, skipped unless `RE_TEST_LICENSE_FILE` and `RE_TEST_PUBKEY_FILE` are set; no public-key variable → decode skipped, structure check only; `*` matches any FQDN; `*.example.com` does not.
  - `re_license_file`: empty, `~` expansion, unset.
  - `re_license_guard`: valid file in a temp dir outside the repo → 0; inside the repo → 2; **symlink outside → inside** → 2; path with `..` entering the repo → 2; relative → 2; missing, directory, unreadable, empty, no markers, only one marker → 2 each with its message; 0644 file → warning and 0; `--single 2` ignores an invalid `RE_LICENSE_FILE1`.
  - `re_license_status` with a stub REST answer that **contains** `"license": "SECRET-LICENSE-TEXT"` and `"key": "SECRET-LICENSE-TEXT"`: output has the whitelisted fields, `valid` true/false for future/past dates, `daysLeft`, `mode` trial / licensed / licensed-outside-rig, 404, unreachable; `grep SECRET-LICENSE-TEXT` over stdout, stderr and a captured log directory finds nothing.
  - `re_license_apply`: the stub `kubectl` receives the text on stdin and `--from-file=`; `argv` (calls.log) never contains the text.
- `test_deploy.sh` (extend): `gcp-deploy.sh --plan-only` with a license inside the repo → exit 2 and no `tofu` call; with no license → output contains `trial mode (30 days, 4 shards)`; `--destroy` with a bad path → not blocked.
- `test_cluster_json.sh` (extend): `rec.license` present with the documented keys; `--no-secrets` does not change it (it is not a secret); no `license`/`key` field anywhere in the JSON (no object with a `key` field, and `rec.license` has no `license` text field).
- Step 02a / `rec.yaml` rendering test: with a file → `licenseSecretName: rec-a-license`, secret created before the REC apply (order in `calls.log`); without → no such line.
- `05-get-cluster-info.sh` test: prints the `🎫` line, valid and expired variants.
- Lint: shellcheck on the new test file; `chmod 700`.

Real run on GCP (host, once): a real license obtained for `rec-a.rec.svc.cluster.local` → deploy → `kubectl get rec` shows `LICENSE STATE Valid`, step 05 shows the line, `shards_limit` matches the file; then the same with a wrong-name or expired file to see how the operator and the REST API actually answer (this settles the risk below).

## Dependencies & risks

- No new library: `kubectl`, `jq` (≥ 1.6 for `fromdateiso8601`), `curl` inside the pod (already used by step 04).
- **Riskiest: how the cluster reacts to a key it rejects** (a name that does not match, an invalid or expired key): the docs do not say whether the REC stays `Running`, what `LICENSE STATE` reads, or whether the REST `PUT` fails. With the public key the rig refuses a bad file **before** the deploy; without it the cluster is the only judge. De-risk with a real run on GCP (a real file, then an expired one) to learn the actual answers; `re_license_status` reports what the cluster says and only adds interpretation (`valid`, `mode`).
- **License request FQDN:** a license that names one FQDN is only good for that `<rec>.<ns>.svc.cluster.local`: a change of `RE_ALIAS` or `NS` invalidates it (the pre-check refuses it). A wildcard license avoids this.
- A license that is committed by accident is the worst outcome: the guard is the control, so it must run on every path that can read the file, and its test must include symlinks.
- `kubectl apply` of the Secret leaves the license in the `kubectl.kubernetes.io/last-applied-configuration` annotation of the Secret (readable by anyone who can read Secrets in the namespace, as is the Secret itself): acceptable for a demo, but prefer `create --dry-run=client -o yaml | kubectl replace --force`/`apply --server-side` if the plan finds the annotation unwanted.
- The trial limits (30 days, 4 shards) are taken from the cluster's answer; if Redis changes them, the wording follows the data, the README text does not.
- No public key is committed: `RE_LICENSE_PUBKEY_FILE` is the user's. A user who sets neither gets the cluster's verdict only.
- Docs to update with the implementation: README §1.4 (replace "paste the license" by the config variable), `docs/single-cluster.md` (§2 table, §7 contract, §8), `docs/TODO.md`, `CLAUDE.md`, a short ADR "license file outside the repository".

Recommended next step: `/plan-feature rec-license`.
