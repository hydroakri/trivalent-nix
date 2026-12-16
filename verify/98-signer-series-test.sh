#!/usr/bin/env bash
# 98-signer-series-test.sh -- offline regression test for the SLSA signer pin (#77).
# Uses a real upstream provenance signed by attest_actions.yml@v0.2.3 while the pin is
# the v0.2 SERIES: patch tags must verify, other series and a wrong digest must not.
# Needs cosign + jq on PATH; no network.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/fingerprint.env"
. "$here/lib/provenance.sh"
B="$here/testdata/provenance/159.0.8154.107-449345-x86_64.signer-v0.2.3.json"
SHA=855f4f75c9ff090f3ba0c7ae0b345fe9774137f6f3d66b253253781316f30505
BASE="${SLSA_SIGNER_ID%@*}"
fail=0
check() { # <want-rc> <signer> <sha> <label>
  prov_verify_bundle "$B" "$here/sigstore-trusted-root.json" "$3" "$2" "$SLSA_BUILDER_ID" \
    "$SLSA_SOURCE_URI" "$SLSA_SOURCE_BRANCH" >/dev/null 2>&1
  rc=$?
  if { [ "$1" = ok ] && [ $rc -eq 0 ]; } || { [ "$1" = bad ] && [ $rc -ne 0 ]; }; then
    echo "PASS  $4"
  else
    echo "FAIL  $4 (rc=$rc)"; fail=1
  fi
}
check ok  "$SLSA_SIGNER_ID"      "$SHA" "pinned series accepts the v0.2.3 patch tag"
check bad "$BASE@refs/tags/v0.3"  "$SHA" "a different minor series is refused"
check bad "$BASE@refs/tags/v0.20" "$SHA" "v0.2 does not prefix-match v0.20.x"
check bad "$SLSA_SIGNER_ID" 0000000000000000000000000000000000000000000000000000000000000000 "wrong digest is refused"
exit $fail
