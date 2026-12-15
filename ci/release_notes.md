<!--- Release Notes for v5.0.0 -- Do not move --->
# Release Notes for the BOSH Genesis Kit v5.0.0

This is a major release because several changes need an operator to act before the next deploy. We list those first, then the Genesis versions this kit needs, then the BOSH releases it deploys, and then the fixes and features since v4.3.1.

## Breaking changes

**The Proxmox CPI must be 0.9.4 or later.** The kit's check now fails an environment whose `pve_cpi_release_version` is lower than 0.9.4. The kit's default pin moves from 0.8.0 to 0.9.5. If an environment pins its own CPI version, raise it to 0.9.4 or later before the deploy. Environments that use the `pve-ha` feature need CPI 0.10.0 or later, because the feature now writes the `pve.ha` block and no longer writes `pve.placement.dlb` or `use_ha_rules`.

**Literal PVE credentials are refused.** In `bosh-configs.director-cpi.cpis`, each PVE credential must be absent, a single `(( vault "..." ))` call, or an absolute `((/path))` credential reference. A literal value or a `(( grab ... ))` expression now fails the check and the post-deploy step. The kit now entombs `pve_password` and `pve_api_token` in CredHub, and exactly one of the two must be set. The `pve_host`, `pve_user`, and `pve_node` values are no longer entombed. Before deploying, move any literal credential into Vault or CredHub and point the environment at it.

**Existing OpenBao environments must set `openbao_seal`.** A new environment that uses the `openbao` feature now defaults to the static seal. An environment that has already deployed OpenBao and does not set `params.openbao_seal` fails the check, because quietly switching it to the static seal would start a seal migration. Set `openbao_seal` to `shamir` to keep the seal the environment already runs, or to `static` when you mean to migrate, and read the OpenBao section of the manual before choosing the second. The static seal adds a fixed credential at `openbao/seal/static` and a new `openbao-rotate-seal-key` addon for rotating that key.

**The `ocfp` feature now creates a `bloc_worker` UAA client.** Under `ocfp`, the kit now includes `bloc-worker-integration`. The next deploy creates a read-only `bloc_worker` UAA client, generates a new credential at `users/bloc-worker:password`, and publishes four new exodus keys. Genesis does not fix missing secrets on deploy by default, so the first 5.0.0 deploy of an existing `ocfp` director stops at the secrets check. Before that deploy, run `genesis add-secrets <env>`, or deploy with `--fix-secrets`. Any process that compares the director's UAA clients or credentials will also see the additions.

**`trust-parent-bosh` and `trust-bosh` are new in classic environments.** In a classic environment, `trust-parent-bosh` now writes `bosh-variables.trusted_ca_cert` with the parent director's CA first, instead of building the bundle from `params.trusted_certs`, and it refuses a create-env director. The `trust-bosh` feature is also valid in classic environments now. Neither feature was available there in v4.3.1, so no existing classic environment sees a changed bundle. The `ocfp` overlay `ocfp/trust-parent-bosh.yml` is unchanged, so `ocfp` environments, including those that reach it through `bosh_env`, keep the bundle they have. If you adopt either feature in a classic environment, check that the bundle holds every CA the director's VMs must trust. The `bosh-lb` feature in a classic environment now needs the `bosh-lb` VM extension in the parent director's cloud config, and the kit refuses it on a create-env director.

**The post-deploy stemcell step is stricter.** Pinned stemcells upload only after the CPI config succeeds, and a skipped upload now counts as a hook failure. The step warns about stemcells that only some of the director's CPIs hold.

**CredHub 2.17.0 is stricter about its database and its certificate.** When `require_tls` is true, which the classic `external-db` addon sets, CredHub now connects to Postgres with verify-full, so the database certificate's hostname or subject alternative name must match the host the director connects to. To check, run `openssl s_client -connect <db-host>:<port> -starttls postgres` and read the certificate's names. Also, `credhub/server:certificate` must now list the leaf certificate first, and CredHub's pre-start fails when the key does not match that first certificate. To check, run `safe get <vault-path>/credhub/server:certificate` and confirm the first block is the leaf, then compare the public keys with `openssl x509 -noout -pubkey` on the certificate and `openssl pkey -pubout` on `credhub/server:key`. The two outputs must be identical. Environments that use `internal-db` set `require_tls` to false, so only the certificate order and key check applies to them.

**BOSH 284 renders job templates with json gem 3.2.0.** BOSH 283.1.11 shipped json 2.21.2. The newer gem raises an ArgumentError when a template passes unknown options to a JSON call, such as `:indentation => 2` in `JSON.pretty_generate`. A release with that pattern fails to render on the new director. The cf-app-autoscaler kit pins app-autoscaler 15.13.2 for this reason. After the director moves, run `bosh deploy --dry-run` for every deployment, and upgrade any release that fails to render before its next real deploy.

**Rolling back is a redeploy of v4.3.1.** This release ships no director, UAA, or CredHub schema migration. BOSH 283.1.11 and 284.0.0, UAA 79.8.0 and 79.13.0, and CredHub 2.15.25 and 2.17.0 carry the same migration sets, and Postgres moves only from 15.19 to 15.20, a minor release. Redeploying v4.3.1 therefore restores the previous releases on the same data. We still recommend a BBR director backup before upgrading, as a prudent precaution.

**The compiled releases target the ubuntu-noble 1.715 stemcell.** The create-env stemcell pins in an environment file do not move on their own. The director uses a compiled release whose stemcell has the same OS and major version as the deploy's stemcell, so a noble 1.x stemcell still works with the director. The `create-env` command does not compare stemcell versions at all, and it uses the compiled packages whatever stemcell it deploys. We recommend moving `stemcell_url` and `stemcell_sha1` to noble 1.715 as its own step after the kit upgrade. The `source-releases` feature remains available for bosh, uaa, and credhub, which it compiles on the director instead.

## Genesis minimum

The kit declares a Genesis minimum of 3.2.0, the same as v4.3.0 and v4.3.1, but no Genesis 3.2.0 tag exists yet. Use a build from the v3.2.x-dev branch that includes commit 26377daa, "Entomb CPI values for the director using them". The kit's `cpi-config` hook refuses a PVE environment on a Genesis that lacks that commit. Run `genesis version` and confirm that the commit it reports contains 26377daa.

## BOSH releases

The releases that changed since v4.3.1 are listed below. Releases that are not listed keep their versions.

| Release | v4.3.1 | v5.0.0 |
|---|---|---|
| bosh | 283.1.11 | 284.0.0 |
| uaa | 79.8.0 | 79.13.0 |
| credhub | 2.15.25 | 2.17.0 |
| bpm | 1.4.41 | 1.4.46 |
| backup-and-restore-sdk (the `bbr` feature) | 1.20.5 | 1.20.11 |
| os-conf (jumpbox user) | 23.0.3 | 23.0.5 |
| syslog | 12.3.31 | 12.3.34 |
| bosh-dns | 1.39.31 | 1.39.38 |
| bosh-proxmox-cpi (default) | 0.8.0 | 0.9.5 |
| garden-runc (bosh-lite) | 1.101.0 | 1.107.0 |
| aws CPI | 107.3.3 | 107.5.0 |
| gcp CPI | 50.1.9 | 50.1.13 |
| azure CPI | 53.1.9 | 53.1.12 |
| openstack CPI | 56.0.0 | 56.1.2 |
| stackit CPI | 0.1.30 | 0.1.33 |
| vsphere CPI | 98.0.11 | 98.0.15 |
| warden CPI | 45.2.8 | 45.2.13 |
| docker CPI | 0.2.21 | 0.2.27 |

The bosh-deployment overlay moves to cloudfoundry/bosh-deployment commit 20c5ae5a. The `resolute` feature now uses resolute stemcell 1.119 where it used 0.184. The OpenBao, node-exporter, toolbelt, vault-credhub-proxy, and windows-syslog releases keep their versions.

## Fixes and features since v4.3.1

**PVE and the CPI**

- The kit pins bosh-proxmox-cpi 0.9.5 by default and requires 0.9.4 or later.
- The kit entombs the PVE CPI credentials, stops entombing the host, user, and node, and refuses literal credentials.
- The `pve-ha-dlb` feature sets the `pve.ha` block.
- A new test checks that the PVE CPI config carries only keys the `pve_cpi` job spec accepts.
- The manual now explains how to rotate PVE CPI credentials.

**OpenBao**

- The OpenBao seal comes from `params.openbao_seal`, defaults to the static seal for new environments, and keeps the seal an environment was deployed with.
- The init, unseal, status, and post-deploy hooks know which seal is in use.
- The new `openbao-rotate-seal-key` addon rotates the static seal key.
- The check fails when the static seal key is missing, and it fails closed when the seal's escrow record cannot be proven, including when the escrow lives in an external deploying vault.
- The manual documents the static seal, its key custody, migration, and rotation.

**Stemcells**

- The post-deploy step uploads each stemcell pin even when another pin fails, and it names the pinned versions in every retry.
- Each failure prints the exact command that retries the stemcell, with the URL quoted.
- The step reads more stemcell URL and file name shapes, accepts a whole-number version, and warns when a URL variable is unresolved.
- The step checks stemcells that some CPIs cannot use, and it looks up the create-env stemcell sha1 as a scalar.
- The kit's vendored `create-env` stemcells are now noble 1.715 and jammy 1.1542. The stackit-base stemcell stays on jammy 1.1517.

**Classic environments**

- `trust-parent-bosh` and `trust-bosh` work in classic environments, as described above.
- Classic directors attach to the `bosh-lb` extension, and the `bosh-lb` feature is accepted under `ocfp`.

**OCFP and the bloc worker**

- The `ocfp` feature adds a read-only `bloc_worker` UAA client and its credential.
- The kit removes the unused OCFP runtime config fragments and the unused system-metrics release overlay.

**Other changes**

- The UAA user export prints without the YAML::XS module.
- The manual selects the IaaS with `kit.iaas`, documents the OCFP database, and describes unnamed stemcell URLs that upload again on every deploy.
