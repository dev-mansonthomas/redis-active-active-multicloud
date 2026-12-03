# ADR 0016 — The Redis Enterprise license: a file outside the repository, checked before anything is deployed

- **Status:** Accepted 2026-12-02
- **Evidence:** `common/license.sh`, `docs/specs/rec-license.md`, `tests/shell/test_license.sh`.

## Context

A REC without a license runs in trial mode (30 days, 4 shards). The only way to license it was to paste the key in each
Cluster Manager UI. Licenses are customer or evaluation assets: they must never reach git, a log, or a process list. They are
also signed and carry facts (expiry, shard limits, the cluster name they are issued for) that can be read offline with the
signer's public key, so a bad file can be refused before a 9-minute deploy is paid for.

## Decision

- `config.sh` names the file(s): `RE_LICENSE_FILE1`, `RE_LICENSE_FILE2` (the same file may serve both when the license is not bound to a cluster name: internal licenses have no `cluster_name`, or carry `*`). Empty = trial mode, stated plainly.
- **The file must live outside the project**: the resolved path (symlinks and `..` followed) inside `$REPO_ROOT` is refused (exit 2) before any cloud call. Absolute path or `~/` only.
- `RE_LICENSE_PUBKEY_FILE` (the signer's PEM public key, **not in this repository**) enables the offline check: signature, expiry, cluster name. An expired, forged or mis-named license **stops the run before the cloud**; the fix is a new file, or an empty variable. Without the key the checks are skipped with a notice and the cluster is the judge (non-blocking).
- Installation: Secret `<rec>-license` (key `license`) created with `kubectl --from-file` and applied server-side, referenced by `spec.licenseSecretName`. The license text is never printed, logged, written under `yaml/`, or put in `argv`; the REST answer of the cluster is whitelisted through `jq` in the same pipeline.
- The state (valid, expiry, shard limits and usage) is reported by step 05 and `cluster-info-json.sh` (`rec.license`).
- To change or drop a license: destroy and deploy again (a demo lives hours; Redis does not allow returning a licensed cluster to trial mode).

## Consequences

**Positive** — no license in git by construction; a bad file costs seconds, not a deploy; the consumer program gets the shard budget as data.
**Negative** — the check needs the public key from the user; a cluster-name rule beyond exact FQDN or `*` is not recognized (refused, with both strings shown); how the cluster reacts to a key it rejects is still to be observed on a real run.
