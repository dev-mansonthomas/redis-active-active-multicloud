# Fixture: the shipped example is a complete, valid GCP config once its <yourname> placeholder is filled.
# shellcheck source=/dev/null
. <(sed "s/<yourname>/test/" "$REPO_ROOT/config.example.sh")
CLOUD_PROVIDER=gcp
# license variables come from the test's environment (config.example.sh just reset them to empty)
RE_LICENSE_FILE1="${TEST_RE_LICENSE_FILE1:-}"
RE_LICENSE_FILE2="${TEST_RE_LICENSE_FILE2:-}"
RE_LICENSE_PUBKEY_FILE="${TEST_RE_LICENSE_PUBKEY_FILE:-}"
