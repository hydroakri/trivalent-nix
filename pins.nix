# Verified upstream pins. Every hash here was produced by
# verify/10-verify-supply-chain.sh for the given <version-release> (it does the
# full check, incl. the cosign Sigstore chain over the release provenance, and prints a
# ready-to-paste block). lib/verify.nix then RE-checks all of it offline as part
# of `nix build` -- layers 1+2 fully, layer 3 by binding the provenance CONTENT
# (subject hash + builder/source identity) to this exact RPM. The Sigstore
# signature chain is ALSO re-verified there, offline, by cosign against the
# vendored trusted root (verify/lib/provenance.sh handles both provenance formats).
#
# This file is rewritten by `nix run .#update` (see lib/update.nix) --
# .github/workflows/update-trivalent.yml runs it daily, gates the result on
# `nix flake check`, and auto-merges on green. F1 events (key / trusted-root
# change) HALT to a GitHub issue instead of touching this file.
# To bump by hand: `nix run .#update` in a checkout, then `./verify/40-review.sh`.
{
  # constant across versions: the signing key, fetched and checked against
  # SECUREBLUE_GPG_SHA256 / the fingerprint in lib/anchors.nix.
  keyUrl = "https://repo.secureblue.dev/secureblue.gpg";
  keyHash = "sha256-QNitJxS7CYcxU2aNnGRzYqzEhneiwN77DH1ldgQf1VU=";

  # sha256 of verify/sigstore-trusted-root.json (vendored). lib/verify.nix
  # refuses to build if the file on disk doesn't match. Rotate ~yearly when
  # Sigstore announces a root change -- procedure in MAINTENANCE.md.
  sigstoreTrustedRootSha256 = "6494e21ea73fa7ee769f85f57d5a3e6a08725eae1e38c755fc3517c9e6bc0b66";

  # The signed repo index (repomd.xml{,.asc}, primary.xml.zst) is likewise
  # vendored -- in verify/repodata/ -- and GPG-verified in lib/verify.nix layer
  # 2. It is NOT hash-pinned here: upstream rewrites repomd.xml on every publish,
  # so a pin would break the build on every secureblue release. `nix run .#update`
  # refreshes the snapshot alongside each bump.

  x86_64 = {
    versionRelease = "158.0.8127.107-449040"; # trivalent-x86_64-vr
    version = "158.0.8127.107"; # trivalent-x86_64-ver

    rpmUrl = "https://repo.secureblue.dev/Packages/trivalent-158.0.8127.107-449040.x86_64.rpm"; # trivalent-x86_64-url
    rpmHash = "sha256-PgoeIVlRe3iZtihJvQQBBsTTVXQpp60YoZBqpVpE8aY="; # trivalent-x86_64-hash
    rpmSha256 = "3e0a1e2159517b7899b62849bd040106c4d3557429a7ad18a1906aa55a44f1a6"; # trivalent-x86_64-sha256

    # signed repo metadata (repomd.xml{,.asc}, primary.xml.zst) is a vendored
    # snapshot in verify/repodata/ -- GPG-checked in lib/verify.nix layer 2, not
    # pinned here, because upstream rewrites repomd.xml on every publish.

    # SLSA provenance (immutable per release tag)
    intotoUrl = "https://github.com/secureblue/Trivalent/releases/download/158.0.8127.107-449040-x86_64/provenance.intoto.json";
    intotoHash = "sha256-rrAmJQ3hxDoqdgCdBdWOy2ASz2SDpqrZK6rxL2vNPLk=";

    # verified: 2026-12-02  layers 1+2+3 = 0/0/0  key 26B4463ED8F313BC7E3FBDF9D9223AF0F47B3E41
  };

  aarch64 = {
    versionRelease = "158.0.8127.107-449040"; # trivalent-aarch64-vr
    version = "158.0.8127.107"; # trivalent-aarch64-ver

    rpmUrl = "https://repo.secureblue.dev/Packages/trivalent-158.0.8127.107-449040.aarch64.rpm"; # trivalent-aarch64-url
    rpmHash = "sha256-s5R6nQDn8IQ6daEL6Fy9uYRdFOrczp1CaaF+VV8T2Dk="; # trivalent-aarch64-hash
    rpmSha256 = "b3947a9d00e7f0843a75a10be85cbdb9845d14eadcce9d4269a17e555f13d839"; # trivalent-aarch64-sha256

    # signed repo metadata (repomd.xml{,.asc}, primary.xml.zst) is a vendored
    # snapshot in verify/repodata/ -- GPG-checked in lib/verify.nix layer 2, not
    # pinned here, because upstream rewrites repomd.xml on every publish.

    # SLSA provenance (immutable per release tag)
    intotoUrl = "https://github.com/secureblue/Trivalent/releases/download/158.0.8127.107-449040-aarch64/provenance.intoto.json";
    intotoHash = "sha256-e7UTdEbOjIVGLYbeUIth0cB58cvk3uj2MB2SprYCCDk=";

    # verified: 2026-12-02  layers 1+2+3 = 0/0/0  key 26B4463ED8F313BC7E3FBDF9D9223AF0F47B3E41
  };
}
