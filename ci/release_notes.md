<!--- Release Notes for v5.0.1 -- Do not move --->
# Release Notes for the BOSH Genesis Kit v5.0.1

This is a patch release. It moves the colocated `openbao` addon to openbao-boshrelease 0.5.1, which ships OpenBao v2.7.4, a security release, so we recommend that every environment that uses the `openbao` feature upgrade. The kit's parameters and hooks are the same as in v5.0.0, the Genesis minimum has not changed, and an environment upgrades without edits.

## BOSH releases

Only the openbao release changed since v5.0.0. Releases that are not listed keep their versions.

| Release | v5.0.0 | v5.0.1 |
|---|---|---|
| openbao | 0.5.0 | 0.5.1 |

The openbao release adds no job properties, and its properties have not changed since 0.4.1. An environment with the `openbao` feature keeps the seal it already runs, so `params.openbao_seal` behaves as it did in v5.0.0.

## What changed in OpenBao

OpenBao v2.7.4 fixes advisories in several areas.

- Parameter and path canonicalization now covers `allowed_parameters`, `denied_parameters`, and policy paths, so policy names can no longer traverse paths (GHSA-6746-jjxj-w8mv).
- Merging policies that give the same path different or removed Control Groups now returns an error (GHSA-w9fh-5cq3-gq56).
- Rotating a namespace root key can no longer overwrite the root namespace's Shamir key encryption key (GHSA-xjrm-7q3h-qvj3).
- The MySQL database plugin rejects `allowAllFiles` in the connection string (GHSA-g232-fw5f-824v), and `sys/pprof/goroutine` forbids `debug=2` (GHSA-cqgp-rm3g-rc9g).
- The UI validates OIDC redirects on error paths (GHSA-p9wc-mwjq-cj66).

The release also carries everything in OpenBao v2.7.3, which v5.0.0 did not include. Entity and group aliases on newly created auth mounts are now case-sensitive by default, and the `case_sensitive_alias` mount option sets this per mount (GHSA-fgmw-h9wp-wc7g). A request forwarded from a standby now honors forwarded client certificate headers, the unauthenticated rekey and generate-root switches, and the request size and duration limits on the active node (GHSA-h8fh-pmch-cjww).

## Upgrade notes

The next deploy of a director with the `openbao` feature replaces the OpenBao binary and restarts the server. A Shamir server restarts sealed, so unseal it with `genesis <env> do openbao-unseal` after the deploy. A static-seal server unseals itself from its key.

Policies that merge Control Groups for one path, or that relied on a non-canonical policy path, need a check after the upgrade. Environments without the `openbao` feature are not affected by this release.
