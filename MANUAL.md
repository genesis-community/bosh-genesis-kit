# BOSH Genesis Kit Manual

The **BOSH Genesis Kit v3** deploys a BOSH Director, either as a standalone management deployment (via `bosh create-env`) or by way of another director. It is based on the upstream [bosh-deployment](https://github.com/cloudfoundry/bosh-deployment) repository, and allows the use of its ops files as Genesis features, as well as Genesis best-practices features from previous versions and support for local ops files.

> **Note:** In this kit, we now use the term "management BOSH" or "mgmt" to refer to standalone BOSH directors deployed via `bosh create-env`. The legacy term "proto-BOSH" is considered deprecated, though it still appears in some code and configuration for backward compatibility.

## Table of Contents

1. [Genesis v3 Compatibility](#genesis-v3-compatibility)
2. [General Usage Guidelines](#general-usage-guidelines)
    - [Deploying as a create-env (Proto-BOSH)](#deploying-as-a-create-env)
    - [Deploying on an existing BOSH director](#deploying-on-an-existing-bosh-director)
3. [Base Parameters](#base-parameters)
    - [BOSH Resurrector Parameters](#bosh-resurrector-parameters)
    - [Sizing and Deployment Parameters](#sizing-and-deployment-parameters)
    - [HTTP(S) Proxy Parameters](#https-proxy-parameters)
4. [Cloud Configuration](#cloud-configuration)
5. [Features](#features)
    - [Feature Relationships and Dependencies](#feature-relationships-and-dependencies)
    - [Cloud Infrastructure Features](#cloud-infrastructure-features)
    - [Blobstore Options](#amazon-s3-s3-blobstore-and-s3-blobstore-iam-instance-profile)
    - [External Database Options](#external-database-external-db-mysql-external-db-postgres)
    - [OCFP Reference Architecture](#ocfp-reference-architecture)
    - [Trust Parent BOSH](#trust-parent-bosh-trust-parent-bosh)
    - [Trust BOSH](#trust-bosh-trust-bosh)
    - [Other Features](#disable-operator-access-skip-op-users)
6. [Available Addons](#available-addons)
7. [Examples](#examples)

## Genesis v3 Compatibility

This kit is fully compatible with Genesis v3.1.0+ and provides enhanced functionality when used with Genesis v3, including:

- Support for `genesis bosh` commands for streamlined BOSH interactions
- Integration with Genesis v3's improved secret management workflow
- Advanced addon execution with reduced operator intervention
- Support for Genesis v3's environment groups and inheritance

### Minimum Genesis Version

This kit requires Genesis v2.8.12 or later, but for full functionality, we recommend using Genesis v3.1.0 or later. The kit automatically checks for Genesis version compatibility during deployment and will fail if run with an incompatible version.

In the code, you will see:
```perl
check_minimum_genesis_version('3.1.0-rc.14')
```

This check ensures that critical features required by the kit are available in the Genesis version being used.

# General Usage Guidelines

As per usual with Genesis kits, you will need a Genesis deployment repository
to contain your environment file.  If you don't already have one from a previous `cf` version, run `genesis init -k bosh/<version>`, where `<version>` is replaced with the current BOSH Genesis Kit version.  If you have this already, you'll need to download the latest copy of this kit via `genesis fetch-kit` from within that directory.

Once in the Genesis `bosh` deployment repository, and run `genesis new <env>` to create a new env file, replacing `<env>` with your desired env.  This will walk you through a wizard that will populate the desired features and the corresponding parameters.

Once you have an env file, you may want to manually change parameters or features. The rest of this document covers how to modify your environment files to make use of provided features.

## Deploying as a `create-env`

On a completely new system, you will have to deploy at least one BOSH director using the `bosh create-env` method, which we call a management BOSH (or mgmt BOSH). These are typically named with a `-mgmt` suffix (e.g., `us-east-1-mgmt`).

> **Terminology Note:** Previously, these directors were called "Proto-BOSH" directors. We have moved to the more descriptive term "management BOSH" or "mgmt BOSH", though you'll still see references to "proto" in some code, feature flags, and prompts for backward compatibility.

When you run `genesis new <env>`, you will be prompted with the following question:

```sh
$ genesis new sample-env
Setting up new environment sample-env based on kit bosh/3.0.5 (dev) ...

Verifying availability of vault 'my-vault' (http://127.0.0.1:8204)...ok

Is this a management BOSH director? (deployed via create-env)
[y|n] >
```

Responding to this question in the positive will prompt you for details needed to deploy with `create-env` method.  Example data is shown below:

```plain
What static IP do you want to deploy this BOSH director on?
> 10.0.12.4

What network should this BOSH director exist in (in CIDR notation)?
> 10.0.12.0/23

What default gateway (IP address) should this BOSH director use?
> 10.0.12.1

What DNS servers should BOSH use? (leave value empty to end)
1st value > 10.0.13.253
2nd value > 10.0.13.254
3rd value >

```

You will then be prompted for selecting the cloud infrastructure you will be deploying it on.

```
What IaaS will this BOSH director orchestrate?
  1) VMWare vSphere
  2) Amazon Web Services
  3) Microsoft Azure
  4) Google Cloud Platform
  5) OpenStack
  6) BOSH Warden

Select choice >
```

What you select will determine most of the rest of the questions in the wizard.  Answer them with the values appropreate to your infrastructure.  You will next be asked to select the blobstore: you can chose between a local blobstore or an external AWS S3 (or compatible) blobstore.

You will finally be offered to edit the generated environment file, which if you chose to do, will open your chosen editor (via your `$EDITOR` variable) with the contents of that file.  If you use `vim` or `emacs` as your system editor, you will also be presented with this manual in a right-side pane.  This gives you the opportunity to fine-tune your deployment with other features not offered in the wizard.  See the Features section below for features and parameters available.

Once you exit from the editor, or chose not to open it, the secrets for the environment will be generated and stored in the vault selected for this deployment repo.  At the completion of that, the wizard completes with intructions on how to deploy your new environment.

```
Parsing kit secrets descriptions ... done. - 1 seconds

Adding 38 secrets for sample-env under path '/secret/sample/env/bosh/':
  [ 1/38] blobstore/ca X509 certificate - CA, self-signed ... done.
---8<--- snipped ---8<---
  [38/38] op/net SSH public/private keypair - 4096 bits ... done.
Completed - Duration: 36 seconds [35 added/3 skipped/0 errors]

New environment sample-env provisioned!

To deploy, run this:

  genesis deploy 'sample-env'


```

You can now deploy your environment using the specified command.

### Known limitation: stemcell alignment on non-PVE create-env

The PVE create-env path has been migrated to ubuntu-noble stemcells and
noble-compiled releases.  The non-PVE create-env paths (vSphere, AWS, Azure,
GCP, OpenStack, STACKIT) currently lag behind that migration: the create-env
stemcell pins in the vendored `bosh-deployment/*/cpi.yml` files (and
`overlay/cpis/stackit-base.yml`) still reference ubuntu-jammy 1.918.x, while
the kit's release overlays reference noble-compiled bpm, credhub, and uaa
tarballs.  The director VM itself boots jammy; jobs compiled for noble may or
may not run on it depending on the release.

Realignment of the create-env stemcell pins with the release overlays is
planned as its own change.  Until it lands, treat non-PVE create-env
deployments as needing manual verification of stemcell/release
compatibility.  PVE and hosted (director-deployed) environments are not
affected.  The `resolute` feature loads the upstream `use-resolute.yml` stemcell
pins on these paths, so it does not share the limitation.

## Deploying on an existing BOSH director

The more common way of deploying a new BOSH environment is under an existing management BOSH director.  You will often have a separate BOSH director for each environment you're using, such as sandbox, dev, qa and prod, on which you will deploy the bosh deployments used by those environments (cf, blacksmith, prometheus, etc.).

You begin the same way as you would for the management BOSH, except when asked if it's a management BOSH, respond no.  You will then be asked the name of the BOSH director's environment that will be used to deploy your new BOSH director.  This cannot be the same name as the new environment, for the obvious reason.  This will be stored in the environment file under `genesis.bosh-env`.

You will then proceed through the same process as the `create-env` version above.

# Base Parameters

All BOSH deployments require some base configuration regardless of the Cloud Infrastructure being targetted or other optional features.  There are also optional configurations to override defaults for the base deployment.  These can be specified under the `params:` key in the environment's YAML flie.

- `static_ip` - The static IP address to deploy the BOSH director to.  This must exist within the static range of the `bosh_network`   
  **Required**
- `ntp` - A list of NTP hosts to use.
  *Default:* `[0.pool.ntp.org, 1.pool.ntp.org]`.  These defaults, however, often get changed by the IaaS feature flag (see below) in use.
- `session_timeout` - How long should authenticated sessions (via the CLI) last, in days.
  *Default:* `1`
- `bosh_hostname` - The hostname to assign the BOSH director.
  *Default:* `bosh`.
- `trusted_certs` - An optional list of PEM-encoded CA certificates, which will be installed on all BOSH-deployed VMs as part of the trusted system root bundle.
- `availability_zones` - An array (typically with just one member) of availability zones as named in your BOSH cloud config to deploy the BOSH director to.
  *Default:* This typically defaults to `[ z1 ]`, except for in AWS, where it defaults to the name of your region, with `a` appended to it (e.g. `[ us-east-2a ]`).
- `ca_validity_period` - Validity period of generated X.509 CA Certificates, expressed in years (#y), months (#m), days (#d) or hours (#h)
  *Default:* `3653d`
- `cert_validity_period` - Validity period of generated X.509 Certificates, expressed in years (#y), months (#m), days (#d) or hours (#h)
  *Default:* `1096d`
- `credhub_min_days_generated_ca_cert` - The minimum validity period that credhub will use when generating CA certificates, regardless of what the variables definition states.
  *Default:* 3653 # 10 years, average leap years and rounding.
- `credhub_min_days_generated_leaf_cert` -  The minimum validity period that credhub will use when generating leaf (non-CA) certificates, regardless of what the variables definition states.
  *Default:* 1096 # 3 years


## BOSH Resurrector Parameters
for more information about the health monitor/resurrector
https://bosh.io/docs/resurrector/

- `resurrector_minimum_down_jobs` - If the total number of instances that are down in a deployment (within time interval T) is below this number, the Resurrector will always request to fix instances. This decision takes precedence to the percent_threshold check when the # of down instances ≤ minimum_down_jobs. Default is 5.
- `resurrector_percent_threshold` - If the percentage of instances that are down in a deployment (within time interval T) is greater than the threshold percentage, the Resurrector will not request to fix any instance. Going over this threshold is called "meltdown". Default is 0.2 (20%)
- `resurrector_time_threshold` -  Time interval (in seconds) used in the above calculations. Default is 600

## Sizing and Deployment Parameters

- `bosh_network` - The name of the network (per cloud-config) where the BOSH director will be deployed.  *Default:* `bosh`.
- `bosh_vm_type` - The name of the `vm_type` (per cloud-config) that will be used to deploy the BOSH director VM.
  *Default:* `large`.
- `bosh_disk_pool` - The name of the `disk_type` (per cloud-config) that will be used to back the persistent storage of the BOSH director VM.
  *Default:*  `bosh`.

## HTTP(S) Proxy Parameters

- `http_proxy` - (Optional) URL of an HTTP proxy to use for any outbound HTTP (non-TLS) communication.

- `https_proxy` - (Optional) URL of an HTTP proxy to use for any outbound HTTPS (TLS) communication.

- `no_proxy` - A list of IPs, FQDNs, partial domains, etc. to skip the proxy and connect to directly.  This has no effect if the `http_proxy` and `https_proxy` are not set.


# Cloud Configuration

If you are not deploying a proto-BOSH director (i.e. you have not
activated the `proto` feature), Genesis will use your cloud config
to figure out how to provision the BOSH VM.  The defaults are
shown below.  Feel free to override them in your environment, if
you would rather they use entities already existing in your cloud
config:

```
params:
  bosh_vm_type:   small  # at least 1 CPU and 2GB of memory
  bosh_network:   bosh
  bosh_disk_pool: bosh   # at least 50GB of space
```

# Features

## Features Provided by the Genesis Kit

This kit provides optional (and some mandatory) features that can be added to the base environment to augment its behaviour.  Each feature can be configured using various parameters, that are specified under `params:` in the environment file, and by secrets, which are found in vault under `secret/<env-name>/bosh/`

## Feature Relationships and Dependencies

Features in this kit can interact with and depend on each other. Understanding these relationships is important when building your environment configuration.

### Core Feature Dependencies

- **Management BOSH**: If `genesis.use_create_env` is set to `true` or if the `proto` feature is activated, the kit will enforce management BOSH mode and add the `+proto` virtual feature. This is used for deploying standalone BOSH directors via `bosh create-env`.

- **IaaS Providers**: You must name exactly one IaaS in `kit.iaas`, one of `aws`, `azure`, `google` (or `gcp`), `openstack`, `pve`, `stackit`, `vsphere`, or `warden`. The IaaS is not a feature. See [Cloud Infrastructure Features](#cloud-infrastructure-features).

### AWS-Related Features

- When `kit.iaas` is `aws`:
  - If `iam-instance-profile` is not enabled, the `+aws-secret-access-keys` virtual feature is added
  - If using `s3-blobstore` without `s3-blobstore-iam-instance-profile`, the `+s3-blobstore-secret-access-keys` virtual feature is added

### OCFP Architecture Dependencies

- When using `ocfp`:
  - If `internal-blobstore` is enabled, the `+internal-blobstore` virtual feature is added
  - It is invalid to have both `internal-db` and `external-db-no-tls` features together
  - If `internal-db` is not specified, the `+ocfp-ext-db` virtual feature is added
  - For OCFP management environments (with `-mgmt` suffix), `genesis.use_create_env` must be enabled, and the `+proto` feature is automatically added to deploy as a management BOSH

### Blobstore Dependencies

- When not using `ocfp`:
  - If using `s3-blobstore` or `minio-blobstore`, the `+internal-blobstore` virtual feature is added
  - If using `external-db-postgres` or `external-db-mysql`, the `+external-db` virtual feature is added

### External Database Features

The kit supports the following external database options:
- `external-db-postgres` - Use external PostgreSQL database
- `external-db-mysql` - Use external MySQL database

These features are refused under `ocfp`. An OCFP environment reads its database connection details from Vault unless it lists `internal-db`, as described under [OCFP External Database Integration](#ocfp-external-database-integration).

### OpenBao Colocation

- The `openbao` feature is valid on both `create-env` (management) directors
  and director-deployed environments, with or without `ocfp`.

- `openbao` and `vault-credhub-proxy` are mutually exclusive at the default
  port: both bind port 8200 on the director's address. Set `openbao_port` to
  a non-default port to combine them.

- When a bloc's management director hosts OpenBao as its secrets provider,
  the director must be deployed (and its OpenBao initialized and unsealed)
  before any environment that uses it as a vault, and secrets migration into
  it (e.g. `ocfp vault migrate`) happens after initialization.

### BOSH Backup and Restore

- The `bbr` feature is independent of the IaaS and of the database choice, and it works on `create-env` directors as well as director-deployed ones.

- The feature also composes with `skip-op-users`. In that case the kit supplies the `os-conf` release itself, because the files that normally bring the release in are not part of the merge.

- On a director that keeps its own database, the feature adds an SDK release, and that release has to ship a PostgreSQL client that matches the server the `postgres` job runs. The `bbr` section under Additional Features spells out how the pairing stands today, and what to recheck when either pin moves.

### Virtual Features

The kit uses several "virtual features" (prefixed with `+`) to handle internal dependencies:
- `+aws-secret-access-keys`
- `+s3-blobstore-secret-access-keys`
- `+internal-blobstore`
- `+external-db`
- `+ocfp-ext-db`
- `+proto`

These virtual features are managed internally by the kit and should not be manually specified in your environment file. They are automatically added based on other feature selections.

### Management BOSH vs Regular BOSH Deployments: `proto` feature

As mentioned in the General Usage Guidelines above, while it is normally expected that a BOSH environment will be deployed by a parent BOSH environment, there needs to be at least one BOSH environment that is deployed via the `bosh create-env` method, which we now call a "management BOSH" (previously called "proto-BOSH").

In the environment file, this is represented by the `proto` feature, which is automatically added when:
- `genesis.use_create_env` is set to `true` in your environment file, or 
- You indicate that the environment is a management BOSH during environment creation, or
- You explicitly add the `proto` feature to your environment's feature list

> **Note on Terminology:** The feature is still called `proto` for backward compatibility, even though we now refer to these as "management BOSH" directors in documentation.

When deploying a management BOSH (with the `proto` feature), there are additional parameters required, depending on the Cloud Infrastructure selected.

The following parameters **only** apply to management BOSH deployments, and are common across the various Cloud Infrastructure:

  - `subnet_addr` - The network (in CIDR format) that the proto-BOSH director will be deployed into.
    Example: `10.4.0.0/24`. 
    **Required**
  - `default_gateway` - The IP address of the network gateway (usually a router) that this BOSH director should send all of its network traffic through, by default.
    **Required**
  - `persistent_disk_size` - How big to make the BOSH persistent disk, in megabytes.
    *Default:* `32768`, or 32GB.
  - `dns` - A list of DNS servers (by IP) to consult for name resolution.
    *Default:* `[8.8.8.8, 8.8.4.4]`, but specific cloud infrastructure choices may override it.

Please note that `create-env` and `delete-env` commands have additional
operating system-specific dependencies and (sometimes) limitations documented
in [bosh-cli manual][1].

### Cloud Infrastructure Features

Each environment must name the infrastructure the BOSH director deploys to in `kit.iaas`. This determines which Cloud Provider Interface (CPI) will be selected, as well as the required parameters needed to function.

```yaml
kit:
  name: bosh
  iaas: vsphere
```

The IaaS used to be selected by listing it as a feature, and that form is deprecated. A classic environment that still lists its IaaS as a feature gets a warning when the feature matches `kit.iaas`, or when `kit.iaas` is unset and Genesis derives the IaaS from the feature. Every other form is an error, which covers an IaaS feature in an `ocfp` environment, one that disagrees with `kit.iaas`, and the old `<iaas>-cpi` and `<iaas>-init` features.

#### Supported Infrastructure Providers

* `vsphere` - for deploying to VMWare vSphere
* `aws` - for deploying to Amazon Web Services
* `azure` - for deploying to Microsoft Azure
* `google` - for deploying to Google Cloud Platform
* `openstack` - for deploying to OpenStack
* `stackit` - for deploying to STACKIT (Open Telekom Cloud)
* `pve` - for deploying to a Proxmox VE cluster
* `warden` - for deploying to BOSH Warden containers (typically for development environments)

#### Deploying to Amazon Web Services: `aws`

To deploy a BOSH director onto Amazon Web Services, set `kit.iaas: aws` and provide the following parameters:

  - `aws_region` - The AWS region you wish to deploy to.
    **Required**.
  - `aws_default_sgs` - A list of security groups (SGs) that will apply to all VMs that BOSH deploys.
    **Required**.
  - `aws_key_name` - The name of the EC2 keypair to use when deploying EC2 instances. 
    *Default:* `vcap@<genesis environment>`.
  - `aws_ebs_encryption` - Enables Amazon EBS volume encryption for ephemeral disk.
    *Default:*  `false`

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `aws_subnet_id` - The AWS ID of the network subnet in which you wish to deploy your management BOSH director.
    **Required**.
  - `aws_security_groups` - A list of security groups that will apply to the management BOSH director itself.
    **Required**.
  - `aws_instance_type` - The EC2 instance type to use for deploying the management BOSH director.
    Default:*  `m4.large`.
  - `aws_disk_type` - What type of disk to use for the management BOSH director's persistent storage.
    *Default:* `gp2`.
  - `ephemeral_disk_size` - Size of the ephemeral disk on the director VM, in Mb.
    *Default:* `25000`

If you are using AWS IAM Instance Profiles instead of access keys, activate the `iam_instance_profile` feature. In this case, you will no longer need an access key pair. If this deployment is a management BOSH, then you will need to provide
the following param:

  - `aws_proto_iam_instance_profile` - The instance profile to associate with the management BOSH director you are deploying.
    **Required if proto feature enabled**

Keep in mind that if this is a management BOSH deployment, it will cause both the `create-env` temporary BOSH and the deployed management BOSH to use IAM Instance Profile. This means that the bastion host you are deploying from will need to
have an IAM Instance Profile associated with it already. If you need the bastion host to use access keys, that will require manual overrides.

If you are not using IAM Instance Profiles, then you will need to provide the following secrets in the vault.  They will be populated by either using `genesis new` or by running `genesis add-secrets`.

  - `aws/access_key` - The Amazon Access Key ID (and its counterpart secret key) for use when dealing with the Amazon Web Services API.  

  - `aws:secret_key` - The Amazon Secret Key, the complementary component to the Access Key ID.

#### Deploying to Microsoft Azure: `azure`

To deploy a BOSH director onto Microsoft's Azure cloud platform, set `kit.iaas: azure` and provide the following parameters:

  - `azure_resource_group` - The resource group to place all BOSH-deployed VMs into.  This must match the resource group that BOSH itself was deployed to (for non-proto-BOSHes), or it will be unable to communicate back to the parent BOSH.
    **Required**
  - `azure_default_sg` - The name of the default security group to place BOSH-deployed VMs into.  This security group must exist within the `azure_resource_group`.
    **Required**
  - `azure_environment` - Which Azure cloud to deploy into (i.e.
    AzureCloud, AzureChinaCloud, AzureUSGovernment, etc.).
    *Default:* `AzureCloud`

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `azure_virtual_network` - The name of the Azure virtual network you wish to deploy your management BOSH director into.
    **Required**

  - `azure_subnet_name` - The name of the Azure subnet you wish to deploy to, which must exist within your `azure_virtual_network`.
    **Required**

  - `azure_instance_type` - The Azure compute instance type to use for deploying the management BOSH director.
    *Default:* `Standard_D1_v2`.

  - `azure_persistent_disk_type` - What type of disk to use for the management BOSH director's persistent storage.  If you specify this, you must be sure to match the disk type to the chosen instance type.
    Defaults to `Standard_LRS`.  


The following secrets will be pulled from the vault during deployment, and are put in vault using `genesis new` or `genesis add-secrets` for the environment.

  - `azure:client_id` - Azure Client ID
  - `azure:client_secret` - Azure Client Secret
  - `azure:tenant_id` - Azure Tenant ID
  - `azure:subscription_id` -  Azure Resource Group to be used by BOSH to deploying VMs

#### Deploying to Google Cloud Platform: `google`

To deploy a BOSH director into Google's Cloud Platform, set `kit.iaas: google` and provide the following parameters:

  - `google_project` - The name of the Google Cloud Platform project to deploy to.  This must be the internal ID (the one with a randomized number at the end).
    **Required**

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `google_network_name` - The name of the Google Virtual Network to deploy the management BOSH director into.
    **Required**
  - `google_subnetwork_name` - The name of the Google Virtual Network Sub-network to deploy the management BOSH director into. This must exist within the given `google_network_name`.
    **Required**
  - `google_availability_zone` - The name of the Google Availability Zone into which to deploy the management BOSH director compute instance.
    **Required**
  - `google_tags` - A list of tags to attach to the management BOSH director compute instance.
    **Required**
  - `google_machine_type` - The type of compute instance to allocate for the management BOSH director.
    *Default:* `n1-standard-2`
  - `google_disk_type` - What type of disk to provision for the management BOSH director's persistent storage.
    *Default:* `pd-standard`
  - `ephemeral_external_ip` - Determines if an external ip is provided for the instance.
    *Default:* `false`
  - `ephemeral_disk_size` - The size of the ephemeral disks, in GB.
    *Default:* `40`

The following secrets will be added to the vault during `genesis new` or `genesis add-secrets` for the environment, then pulled from the vault on deployment:

- `google:json_key`  - Your IAM service account will have credentials in the form of a JSON blob that must be given to BOSH in order to communicate with the  Google Cloud Platform APIs.

#### Deploying to Openstack: `openstack`

To deploy a BOSH director onto an OpenStack virtualization cluster, set `kit.iaas: openstack` and provide the following parameters:

  - `openstack_auth_url` - The full URL to the OpenStack authentication backend.
    **Required**

  - `openstack_region` - What region to deploy the BOSH director to.  **Required**

  - `openstack_ssh_key` - The name of the SSH key to use when provisioning virtual machines.  This key will be placed on the VMs, allowing operators to troubleshoot them.
    **Required**

  - `openstack_default_security_groups` - A list of security groups to apply to BOSH-deployed VMs by default.
    **Required**

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `openstack_network_id` - The UUID of the OpenStack Network to deploy the management BOSH director into.
    **Required**

  - `openstack_flavor` - The OpenStack flavor to use for the management BOSH director VM.
    **Required**

  - `openstack_az` - The availability zone to deploy the management BOSH director VM into.
    **Required**

The following secrets will be pulled from the vault:

  - `openstack/creds:username`  - The OpenStack username.
  - `openstack/creds:password` - The password for the OpenStack username.
  - `openstack/creds:project` - The name of the OpenStack project under which to create the VMs.
  - `openstack/creds:domain` - The name of the OpenStack domain to use.

#### Deploying to VMWare vSphere: `vsphere`

To deploy a BOSH director onto a vCenter-managed vSphere ESXi cluster (v5.5 or newer), set `kit.iaas: vsphere` and provide the following parameters:

  - `vsphere_datacenter` - The name of the vSphere data center where BOSH will deploy things.
    **Required**

  -  `vsphere_clusters` - A YAML list of vSphere cluster names where BOSH will deploy service VMs.  The clusters listed in must exist within the specified data center.  Each cluster can be a string, or a hash in the form of `{<cluster_name>: {resource_pool: <resource_pool_name>}}`
    **Require at least one**

  - `vsphere_ephemeral_datastores` - A YAML list of data store names where the BOSH director will store ephemeral (operating systems) disks.

    **Required**

  - `vsphere_persistent_datastores` - A YAML list of data store names where the BOSH director will store persistent (data) disks.
    **Required**

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `vsphere_network` - The name of the vCenter virtual network to deploy the management BOSH director into.
    **Required**
  - `vsphere_disk_type` - The type of disk allocation to use for the management BOSH director's persistent storage.
    *Default:* `preallocated`.
  - `vsphere_cpu` - How many virtual CPUs to allocate for the management BOSH director.
    *Default:* `2`
  - `vsphere_ram` - How much memory to allocate for the management BOSH director, specified in megabytes.
    *Default:* `8192`
  - `vsphere_disk` - How much persistent storage to allocate for the management BOSH director, specified in megabytes.  *Default:*`40960`

The following secrets will be created during `genesis new` or `genesis add-secrets`, and pulled from the vault when deploying:

- `vsphere:address` - The IP address of your vCenter (VCSA) server that manages the vSphere environment to deploy to.
- `vsphere:user` - The username for authenticating to your vCenter server.
- `vsphere:password` - The password for authenticating to your vCenter server.


#### Deploying to STACKIT: `stackit`

To deploy a BOSH director onto a STACKIT (Open Telekom Cloud) virtualization cluster, set `kit.iaas: stackit` and provide the following parameters:

  - `stackit_auth_url` - The full URL to the STACKIT authentication backend.
    **Required**

  - `stackit_region` - What region to deploy the BOSH director to.  **Required**

  - `stackit_ssh_key` - The name of the SSH key to use when provisioning virtual machines.  This key will be placed on the VMs, allowing operators to troubleshoot them.
    **Required**

  - `stackit_default_security_groups` - A list of security groups to apply to BOSH-deployed VMs by default.
    **Required**

If you are deploying a management BOSH (with the `proto` feature), it requires additional configuration:

  - `stackit_network_id` - The UUID of the STACKIT Network to deploy the management BOSH director into.
    **Required**

  - `stackit_flavor` - The STACKIT flavor to use for the management BOSH director VM.
    **Required**

  - `stackit_az` - The availability zone to deploy the management BOSH director VM into.
    **Required**

The following secrets will be pulled from the vault:

  - `stackit/creds:username`  - The STACKIT username.
  - `stackit/creds:password` - The password for the STACKIT username.
  - `stackit/creds:project` - The name of the STACKIT project under which to create the VMs.
  - `stackit/creds:domain` - The name of the STACKIT domain to use.

#### Deploying to Proxmox VE: `pve`

To deploy a BOSH director onto a Proxmox VE cluster, set `kit.iaas: pve` in the environment file. The connection parameters (`pve_host`, `pve_user`, `pve_node`, `pve_vm_storage`, `pve_disk_storage`, `pve_network_bridge`, ...) are prompted by `overlay/cpis/pve.yml`; under the `ocfp` feature they come from `secret/config/<bloc>/<scope>/cpi/pve` instead, via `ocfp/pve/base.yml`.

The director's cpi config carries every `bosh-configs.cpi` key the kit maps onto a `pve_cpi` job property, along with any key the kit doesn't model, which passes through as a context override. CPI 0.9.4 and later reject a `pve_*` context key, or a key under `pve:` or `agent:`, that the `pve_cpi` job spec doesn't define, and they ignore any other top-level key. That's why the kit keeps the `pve_*` keys it consumes itself out of the cpi config. Those keys stay valid in the environment file, where the kit reads them:

  - `pve_host_operator`
    The API address that `bosh create-env` uses from the operator's machine. The director's own CPI uses `pve_host`.

  - `pve_disk_format`
    The `disk_format` cloud property on the director's disk types. The CPI's default for every disk it creates comes from `pve_vm_disk_format`, which maps to `pve.vm_disk_format`. The kit defaults that key to `raw`, while the CPI's own default is `qcow2`.

  - `pve_bosh_cpu`, `pve_bosh_ram`, and `pve_bosh_disk`
    The director VM's size in the cloud config.

  - `pve_compilation_cpu`, `pve_compilation_ram`, and `pve_compilation_disk`
    The compilation VMs' size in the director's cloud config.

The kit reads only the flat form of these keys. A nested form, such as `disk_format` under `bosh-configs.cpi.pve:`, is dropped from the cpi config too, and the kit warns that it ignored it.

The CPI itself is not shipped with BOSH, so the kit names a `bosh-proxmox-cpi` release to colocate on the director. It defaults to the latest release the kit was validated against:

  - `pve_cpi_release_url` - Where BOSH fetches the release tarball from.
    Defaults to the published GitHub release. Accepts a `file://` URL for a locally built tarball -- on the `create-env` path the file must exist on the machine running `genesis deploy` (typically the bastion).

  - `pve_cpi_release_version` - The version recorded in the tarball's `release.MF`.
    Defaults to the version of the release `pve_cpi_release_url` points at.

  - `pve_cpi_release_sha1` - The sha1 of that tarball.
    Defaults to the sha1 of the release `pve_cpi_release_url` points at.

Override all three together; a version that disagrees with the tarball's own `release.MF` fails at upload, well after the deploy has started. Read the authoritative value out of the tarball rather than guessing it: `tar -xzOf <tgz> release.MF | grep version`.

The release was published as `bosh-pve-cpi` through 0.4.0 and renamed to `bosh-proxmox-cpi` at 0.5.0, repository and tarball with it. The colocated job is still `pve_cpi`, so cpi-config entries and property paths are unaffected, but the name BOSH reads out of `release.MF` changed and the kit now declares the new one. Pinning a pre-0.5.0 tarball through these three params therefore fails: the tarball names itself `bosh-pve-cpi` while the manifest entry says `bosh-proxmox-cpi`.

Environments predating this default set `pve_cpi_release_path`, a bare filesystem path that the kit joined onto `file://` itself. That parameter is gone, and `genesis check` fails naming its replacement rather than silently deploying the default release in place of the tarball the environment intended.

`genesis check` fails a `pve_cpi_release_version` below 0.9.4, because the kit's cpi configs need that version, as the next section explains. A development build such as `0+dev.1` can't be compared, so the check passes it with a warning, and we confirm that the build includes CPI commit `6953b44b` before deploying it.

##### PVE CPI credentials

The CPI authenticates to Proxmox VE with either an API token or a password, never both. Under the `ocfp` feature the kit reads them from `api_token` and `password` in `secret/config/<bloc>/<scope>/cpi/pve`, and an env file can override either one with `bosh-configs.cpi.pve_api_token` or `bosh-configs.cpi.pve_password`. Exactly one of the two must be set. An empty value counts as absent, and an env-file null clears the vault value, so an env that moves from a token to a password sets `pve_api_token: ~` beside the new password. If both are set, or neither is, the cpi-config hook stops and names where each value came from.

The kit entombs the credential into CredHub, so each cpi config carries a `((...))` reference instead of the value. The director's own copy is entombed into its own CredHub, and the copy a parent director holds for a child is entombed into the parent's. The host, user, and node aren't secret, so they're written into the cpi config as plain values.

A few rules keep the credential intact on its way there:

  - Quote a credential in the env file.
    YAML reads an unquoted number as a number, so it may have lost its original spelling before the hook ever sees it, and an unquoted `1e3` would be stored as `1000`. The hook can catch some of these mistakes, and it refuses a map, a list, a boolean such as an unquoted `true`, and the exact value `0`, because Genesis won't store a secret that reads as false. It can't tell a number from the string it was meant to be, so we quote every credential value.

  - Point at a value that's already in CredHub with `((/absolute/path))`.
    The hook passes a reference through as written. A vault value that is itself shaped like a reference is refused, because the kit can't tell it from a real one.

  - Keep credentials out of every other key.
    The hook refuses a cpi config that holds a plaintext value at a credential path, at a property named like a credential such as `pve_proxy_password`, or as the password inside a URL such as `agent.mbus`, and the message names the key.

These configs need bosh-proxmox-cpi 0.9.4 or later on every director that reads them. That includes each director's own CPI and the CPI of every parent director that holds a child's copy. From 0.9.4 the CPI treats the credential keys as a group, so a config that names a token can't quietly inherit the director's password, or the other way round, and on an older CPI a child's config held by its parent could create VMs with the parent's credential. The version check above sees only the env's own pin, so we upgrade parent directors first. The kit also needs a Genesis newer than v3.2.0-rc.24 (commit `26377daa` or later) to route the credentials, and on an older Genesis the cpi-config hook stops and names the capability that's missing.

##### Rotating the PVE CPI credential

Before minting anything, we list every place the bloc's current credential is set or copied, because each one has to move to the new value before the old one is revoked.

  - The OCFP vault
    `secret/config/<bloc>/<scope>/cpi/pve` holds `api_token`, `token_id`, and `token_secret` in token mode, or `user`, `username`, and `password` in password mode.

  - Env-file overrides
    We check every env file in the bloc for `bosh-configs.cpi.pve_api_token`, `api_token`, `pve.api_token`, `pve_password`, `password`, and `pve.password`, whether each is a literal, a `(( vault ))` call, or a `((...))` reference. We also look for `params.pve_api_token` and `params.pve_password`.

  - CredHub values behind references
    Every `((/path))` override names a value in the CredHub of the director that resolves it. Rotating vault doesn't touch these, so we update each one directly.

  - Inline director-cpi entries
    We check every `properties.pve.api_token`, `properties.pve.password`, `properties.pve_api_token`, and `properties.pve_password` under `bosh-configs.director-cpi.cpis`, along with the vault or CredHub paths they name. Where an entry sets both forms, the CPI uses the flat one.

  - The user and its realm
    In password mode the identity is the user together with its realm, and the CPI adds `@<realm>` only when the user has no `@`, with the realm defaulting to `pam`. The cpi configs take the user from `bosh-configs.cpi.pve_user`, `user`, or `pve.user`, and otherwise from vault `cpi/pve:pve_user` or `user`. They take the realm from `pve_realm`, `realm`, or `pve.realm` in the same way. The director job and `create-env` take the user from `bosh-configs.cpi.pve_user`, or otherwise from vault `cpi/pve:user`. Inline entries can set `pve.user` and `pve.realm` or their flat forms, and the flat forms win. Any of these can be a reference, and then its CredHub value belongs on the list too.

  - The director job and `create-env`
    These pick up the vault value on the next deploy, unless a `params` override replaces it.

  - The bastion's `pmx` context
    The bastion builds it from `token_secret`, so we refresh it in token mode.

After a rotation, we redeploy the management director first and then each director it deploys. A parent's copy of a child's cpi config can also be re-uploaded on its own with `genesis <env> bosh-configs upload --type cpi`, while a director's own copy is uploaded only by its post-deploy step. In a bloc with one management director and one OCF director there are three stored copies to check:

| Copy | Lives on | Command |
|------|----------|---------|
| `<mgmt>.pve.bosh.director` | the management director | `genesis <mgmt> b --self config --type cpi --name <mgmt>.pve.bosh.director` |
| `<ocf>.pve.bosh` | the management director | `genesis <ocf> b --parent config --type cpi --name <ocf>.pve.bosh` |
| `<ocf>.pve.bosh.director` | the OCF director | `genesis <ocf> b --self config --type cpi --name <ocf>.pve.bosh.director` |

An env with inline `director-cpi` entries stores its own copy under `bosh-configs.director-cpi.name` instead. Each copy must show `pve.api_token` or `pve.password` as a `((...))` reference, and it must hold no plaintext and no second credential. How we tell that a copy carries the new credential depends on where the credential came from:

| Source of the credential | What the stored copy shows after the rotation | How we confirm it |
|--------------------------|-----------------------------------------------|-------------------|
| The OCFP vault, or an env-file literal | A new `cpi-config-property--pve_api_token--<sha>` name, because the name hashes both the path and the value | The name differs from the one recorded before the rotation |
| An env-file or inline `(( vault ))` call | A `genesis-entombed/<vault-path>--<key>--<sha>` name | The name differs from the one recorded before the rotation, or the value at the referenced path matches the new credential's digest |
| An env-file or inline `((/path))` reference | The same name as before | The value at that path, in the CredHub of each director that resolves it, matches the new credential's digest |

A digest check reads a value without printing it. After `genesis <env> do credhub-login`, we run `credhub get -n <path> -q | shasum -a 256` and compare the result with the digest of the new credential. We then prove that each copy resolves with `cck --report`, which makes the director ask the CPI about every VM in a deployment without changing anything. Every command names its director and its deployment, as in `genesis <mgmt> b --self -d <deployment> cck --report`, `genesis <ocf> b --parent -d <ocf>-bosh cck --report`, and `genesis <ocf> b --self -d <deployment> cck --report`. An env with inline `director-cpi` entries has one CPI per AZ, so we pick at least one deployment for each AZ.

Each deploy prints a diff that shows the old plaintext one last time, both in the terminal and in `~/.genesis/mylogs/last-trace`, so that output shouldn't be pasted anywhere. Each director's CredHub also keeps the old credential under its old name, and those entries can be deleted once the old credential is revoked.

###### Token mode

1. We mint a new token for the same PVE user, with the same privilege-separation setting and a new token id such as `cpi-2026q4`, so the PVE access log can tell the two tokens apart.

2. We save the old value of each stable CredHub reference under a dated rollback path in vault. Vault keeps its own history, and the env files are in git.

3. We write `api_token`, `token_id`, and `token_secret` to vault together, and update each override, CredHub value, and inline entry. Overwriting a stable token path in place is safe, because a token carries its own user and the old token keeps working in PVE until the last step.

4. We redeploy parents first and then children, and check every copy as described above.

5. Once the old token id stops appearing in the access log, we refresh the bastion's `pmx` context and revoke the old token.

Until the last step, rolling back means restoring the previous vault version, reverting the env-file changes in git, putting the old values back at every stable CredHub reference, and restoring the inline entries. We then redeploy parents first and check again.

###### Password mode

A PVE user has only one password, so changing it in place breaks every director the moment it changes. We use a second account instead.

1. We create a second PVE user, such as `ocfp-cpi2@pve`, with the same roles and ACLs as the current one on every path, including any parker storage pool the bloc uses. We compare `pveum user permissions` for both users before going on.

2. We record the rollback state as in token mode, including the old value of every user and realm override and reference.

3. We stage the new credential beside the old one and never overwrite the old one. A cpi config that's already uploaded resolves its references on every CPI call, so overwriting a stable password path would pair the old user with the new password at once. So for every stable `((/path))` password or user reference, we write the new value to a new path, such as `/cpi-config/rotation/2026q4/pve-password`, in the CredHub of each director that reads it, and leave the old path alone. A password that comes from vault needs no staging, because the kit names its CredHub entry by content.

4. In one change, we write `user`, `username`, and `password` to vault and update the env files, moving each user and realm override to the new account and each stable reference to its new path. We write the user with its realm, as in `ocfp-cpi2@pve`, so no realm default can change it.

5. We redeploy parents first and then children, and check every copy as described above. For the identity, every copy, every inline entry, and the deployed director manifest must name the new account, which we read with `genesis <env> b --parent -d <env>-bosh manifest` for a director that a parent deploys. We then watch the access log until the old user stops appearing.

6. We disable the old user, leave it disabled through at least one full deploy cycle, and then delete it, along with its old CredHub paths.

Until the last step, rolling back means re-enabling the old user, reverting the env-file change so every reference points at its old path again, restoring vault, and redeploying in the same order. The old paths still hold the old values, so nothing has to be written back to CredHub.

If a second account isn't possible, or a stable path can't be swapped for a new one, we rotate in a maintenance window instead, and every command names its director.

1. We pause deploys and CI for the bloc.

2. We turn resurrection off on every director, with `genesis <mgmt> b --self update-resurrection off` and `genesis <ocf> b --self update-resurrection off`.

3. We change the password in PVE, write it to every place on the list, and keep the old password under a dated rollback path in vault until the window closes.

4. We redeploy the management director and then each child, and check every copy as described above.

5. We turn resurrection back on for each director with `update-resurrection on`, confirm it with `genesis <env> do resurrection`, and only then resume deploys. That addon doesn't show resurrection configs, so a bloc that uses them checks those separately.

##### Parker VM naming: `pve_parker_prefix`

When the CPI detaches a persistent disk, it parks that disk on a holding VM rather than deleting it, and CPI 0.6.0 names those parkers after a prefix we choose. Each parker is called `<prefix>-parker-<vmid>` and carries a `vm-prefix--<prefix>` tag, and the CPI gathers the parkers that share a prefix into a PVE resource pool called `<prefix>-parker`. A deployment reuses and pools only the parkers whose prefix matches its own, so when we name the prefix after the bloc, two blocs on one PVE cluster will not adopt each other's parkers.

- `pve_parker_prefix`
  This is the prefix itself. On the `ocfp` path it defaults to `params.ocfp_bloc`, which is the bloc name the environment already sets for the shared blobstore path, and it falls back to the literal `bosh` when the environment names no bloc. On the plain path it defaults to `bosh` instead. We override it per environment with `bosh-configs.cpi.pve_parker_prefix`.

The value has to match `^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$`, stay under 46 bytes, and not start with `bosh-lock-`, which the CPI reserves for its cluster-lock pool. The kit emits the property on the director's own CPI job, on the `cloud_provider` block that `bosh create-env` reads, and through the uploaded cpi-config, so all three agree.

There is one thing to know before we turn this on for a cluster that already has parkers. Every parker built before CPI 0.6.0 is named `bosh-parker-<vmid>` and carries no prefix tag, so the CPI reads its prefix as `bosh`. Once we set a different prefix, the CPI stops filling those older parkers and builds fresh ones alongside them. It never renames or deletes them, and the disks they already hold still attach, unpark, and delete the way they always did, so the older parkers drain on their own. Sweep them by hand once they are empty, or set `pve_parker_prefix: bosh` explicitly to put them back in service.

##### Multi-storage placement: the `pve-storage-sets` feature

CPI 0.6.0 can spread disks across a named group of shared NFS storages instead of pinning each disk class to a single pool. The `pve-storage-sets` feature is how we turn that on, and it is opt-in on the `ocfp` path only. Add it to `kit.features` and declare the sets under `bosh-configs.cpi`.

The scalar keys stay in force. `pve_vm_storage`, `pve_disk_storage`, and `pve_stemcell_storage` all remain valid, and they remain the fallback for every role that no set binds. Stemcell templates are never part of a set, so they keep following `pve_stemcell_storage` whatever we do here.

These are the keys the feature reads, all of them under `bosh-configs.cpi`:

- `pve_storage_sets`
  These are the named sets themselves, written as a map. Each set gives exactly one of `names` or a Go RE2 `name_pattern`, along with a `strategy` of `{name, version}` where the name is `spread`, `weighted_free_space`, or `least_utilized` at version 1. Optional `types` has to be `[nfs]`, `shared` has to be true, and `min_free_mb` and `max_utilization_pct` bound how full a member may get. There is no default, so enabling the feature without declaring a set fails the merge and names this key.

- `pve_ephemeral_storage_set`
  It binds new VM root disks and dedicated ephemeral disks to a set, and it defaults to empty, which leaves those disks on `pve_vm_storage`.

- `pve_persistent_storage_set`
  This key binds every new persistent disk to a set. It defaults to empty, which leaves them on `pve_disk_storage`. Placement engages only once one of the two bindings names a set.

- `pve_storage_capacity_domains`
  This key groups storage IDs that draw on one physical capacity budget, usually the shares of one filer. A storage may belong to only one domain. It defaults to an empty map, which the CPI accepts and reads to mean that no storage shares a budget with any other. Declaring a domain can only make placement more cautious, never less, so declare one whenever we are unsure whether two shares sit on the same aggregate.

- `pve_storage_placement_namespace`
  This one names the allocation authority. The value has to stay the same across CPI restarts and across PVE endpoint alias changes, so it defaults to the environment name. It applies to this director's own CPI and is never handed to the parent director, which records the VM it builds for this director under its own namespace.

- `pve_storage_allocation_journal_dir`
  The CPI locks this durable directory while a placement is in flight. It defaults to `/var/vcap/store/pve_cpi/allocations`, which sits on the director's persistent disk, and the `pve_cpi` job provisions it in its pre-start.

Here is the layout the `ocfp-cf1-lab` bloc deploys, with an ephemeral set spanning four NFS shares and a single-member persistent set:

```yaml
kit:
  features:
  - ocfp
  - pve-storage-sets

bosh-configs:
  cpi:
    # The scalar keys stay: they are the fallback, and stemcell templates
    # never join a set.
    pve_vm_storage:       pvuproxcf1_ns_1
    pve_stemcell_storage: pvuproxcf1_ns_1
    pve_disk_storage:     pvuproxcf1_1

    pve_storage_sets:
      ephemeral:
        names: [pvuproxcf1_ns_1, pvuproxcf1_ns_2, pvuproxcf1_ns_3, pvuproxcf1_ns_4]
        types: [nfs]
        shared: true
        max_utilization_pct: 85
        strategy:
          name: weighted_free_space
          version: 1
      persistent:
        names: [pvuproxcf1_1]
        types: [nfs]
        shared: true
        strategy:
          name: spread
          version: 1

    pve_ephemeral_storage_set:  ephemeral
    pve_persistent_storage_set: persistent

    # Declared by filer, because shares on one filer may draw on one aggregate.
    pve_storage_capacity_domains:
      byua0805-nfs:
        members: [pvuproxcf1_ns_1, pvuproxcf1_ns_3]
      byua0806-nfs:
        members: [pvuproxcf1_ns_2, pvuproxcf1_ns_4, pvuproxcf1_1]

    pve_storage_placement_namespace: ocfp-cf1-lab-mgmt
```

The feature writes these properties onto the director's own CPI job and nowhere else. It deliberately leaves the `cloud_provider` block that `bosh create-env` reads on scalar placement, because the CPI refuses a set-managed placement until it can lock the journal directory. During `create-env` the CPI runs on the workstation or the bastion, where `/var/vcap/store` does not exist and nothing provisions it. The director VM's own root and persistent disks therefore follow `pve_vm_storage` and `pve_disk_storage`, and storage sets take over for every VM the director goes on to create.

The feature also mounts the journal directory into the director's BPM worker processes, because the director runs every CPI call inside one of them and BPM gives each job only its own store directory. Without that mount the CPI cannot see the journal it has to lock. Every set-managed placement then fails. The feature sets `director.cpi_additional_volumes` to one entry, which names the same `pve_storage_allocation_journal_dir` that the CPI properties carry. That entry carries `writable: true`, because the CPI writes the journal, and `mount_only: true`, because the `pve_cpi` job's pre-start already creates the directory as `vcap` with mode 0700. The bosh release appends that list to each worker's `unrestricted_volumes`, next to the CPI job and log directories it derives from `director.cpi_job`. This is the only place the kit sets `director.cpi_additional_volumes`, so an environment that needs another volume has to add it alongside the journal rather than on its own.

That property arrived in the bosh release at v283.0.0. The kit's vendored bosh-deployment pins 284.0.0, so a director on the kit's own bosh release already has it. An environment that pins bosh in its own `releases:` block has to keep that pin at 283.0.0 or newer. An older director ignores the property without complaining. Every set-managed placement it tries then fails on a journal the CPI cannot open. On 283.0.0 the worker volumes apply unconditionally, and from 283.1.1 they apply unless we set `director.use_bpm_for_workers` to false.

Three optional CPI properties are left out of the feature on purpose, because each one changes a default we want the CPI to pick for itself:

- `pve.root_storage_set`
  This one separates root disks from ephemeral disks. Left unset, root inherits the ephemeral binding, which is what we want.

- `pve.require_disjoint_storage_sets`
  Left unset, the CPI defaults it to true whenever both bindings exist, which is the conservative reading.

- `pve.storage_status_max_age_seconds`
  Left unset, the CPI defaults it to 5 seconds, and only 1 through 60 are legal.

An environment that genuinely needs one of them sets it through `bosh-configs.director-cpi`, which Genesis uploads verbatim as the director's cpi-config. See the OCFP Multi-AZ / Multi-CPI section below for the nesting those entries have to use. Remember too that a flat `pve_`-prefixed key there uploads without error and is then ignored.

#### Deploying to Bosh Warden Containers: `warden`

To deploy a BOSH director in a "BOSH-Lite" configuration using Warden containers for its deployment, set `kit.iaas: warden`.  **NOTE:** the warden CPI does not support management BOSH deployments (via `bosh create-env`) at this time.

## Blobstore Configuration Options

### Amazon S3: `s3-blobstore` and `s3-blobstore-iam-instance-profile`

Use the feature flag `s3-blobstore` to use a S3 blobstore for the BOSH director and BOSH Agents. This does not provide any auto data migration from the internal WebDAV blobstore. One approach is to inspect releases and manually upload utilizing the `--fix` switch after enabling this feature.

Secrets required in safe at `blobstore/s3`:

* `access_key`
* `secret_key`

Other parameters included in the environment file under `params`:

* `s3_blobstore_bucket`
* `s3_blobstore_region`

To authenticate with the s3 blobstore using IAM instance profiles, activate the `s3-blobstore-iam-instance-profile` feature as well. If done, the `access_key` and `secret_key` values are no longer required in the Vault. Keep in mind that all VMs deployed by BOSH must also be able to authenticate to the blobstore, so an IAM Instance Profile authorized to get secrets from the S3 blobstore must be associated with every VM deployed by this BOSH, including compilation VMs.

Two ways of specifying `iam_instance_profile`:
  - Update cloud_properties of all vm_types in cloud config with `iam_instance_profile`.
    (OR)
  - Add `iam_profile` param to management and regular BOSH directors.

The `s3_blobstore` feature can be used regardless of the Cloud Infrastructure being used, but the `s3-blobstore-iam-instance-profile` feature can only be used if the BOSH director is deployed with the `aws` feature.

You can also use `minio-blobstore` feature to use an external Minio blobstore to use instead of the BOSH internal blobstore.

## Database Configuration Options

### External Database: `external-db-mysql`, `external-db-postgres`

The BOSH Genesis Kit supports using externally provisioned databases for the BOSH Director, UAA, and CredHub components. This provides better scalability, reliability, and maintenance for production deployments.

#### External Database Features

There are two features available for external database integration outside OCFP:

1. **`external-db-postgres`** - For connecting to external PostgreSQL databases
2. **`external-db-mysql`** - For connecting to external MySQL databases

An OCFP environment uses neither feature. The `ocfp` feature reads the database connection details from Vault on its own, as described in [Using an external database under OCFP](#using-an-external-database-under-ocfp).

#### Common External Database Parameters

When using either of the external database features, you'll need to provide:

- `external_db_host` - Hostname of the external database server
- `external_db_ca` - CA certificate to verify the database server's TLS certificate

You can customize the database usernames and names with these parameters:

- `bosh_db_user` - Username for BOSH Director's database authentication (Default: `bosh_user`)
- `credhub_db_user` - Username for CredHub's database authentication (Default: `credhub_user`)
- `uaa_db_user` - Username for UAA's database authentication (Default: `uaa_user`)
- `bosh_db_name` - Name of BOSH Director's database (Default: `bosh`)
- `credhub_db_name` - Name of CredHub's database (Default: `credhub`)
- `uaa_db_name` - Name of UAA's database (Default: `uaa`)

#### TLS Configuration

TLS is enabled by default for connecting to external databases. If your database doesn't support TLS, you can disable it with the `external-db-no-tls` feature.

From credhub 2.17.0, which the kit pins, CredHub verifies a PostgreSQL server's certificate in full when TLS is on. It checks the certificate against `credhub.data_storage.tls_ca` (the `external_db_ca` param, or the `ca` key under OCFP), and it checks that the certificate names the host it connects to. Earlier releases encrypted the connection without checking either. A database whose certificate doesn't carry the host name or IP address in `external_db_host` stops CredHub at startup. Some managed databases, such as Cloud SQL reached by private IP, serve exactly that kind of certificate. For those we can keep the CA check and skip only the host name check, by setting the property ourselves in the environment file:

```yaml
instance_groups:
- name: bosh
  jobs:
  - name: credhub
    properties:
      credhub:
        data_storage:
          hostname_verification:
            enabled: false
```

> **Warning**: Using databases without TLS is not recommended for production deployments as it exposes sensitive data in transit.

#### Using an external database under OCFP

An environment with the `ocfp` feature uses an external database unless it also lists the `internal-db` feature. Without `internal-db`, the kit adds the `+ocfp-ext-db` virtual feature, and it reads the database connection information from the following Vault paths under the environment's secrets base:

- `<secrets_base>db/bosh`: BOSH Director database connection details
- `<secrets_base>db/credhub`: CredHub database connection details
- `<secrets_base>db/uaa`: UAA database connection details

It also adds the CA in `<secrets_mount>certs/dbs:ca` to the trusted certificates.

Each of these paths should contain the following keys:
- `scheme`: Database scheme (e.g., "postgres")
- `username`: Database username
- `password`: Database password
- `hostname`: Database hostname
- `port`: Database port 
- `database`: Database name
- `ca`: CA certificate for TLS verification

#### Using external-db-postgres or external-db-mysql

When using `external-db-postgres` or `external-db-mysql`, you'll need to provide database credentials in Vault:

- `external-db/bosh_user:password`
- `external-db/credhub_user:password`
- `external-db/uaa_user:password`

## OCFP Reference Architecture

The BOSH Genesis Kit provides comprehensive support for the Open Cloud Foundry Platform (OCFP) Reference Architecture, which is a standardized approach to deploying and managing Cloud Foundry and related components in enterprise environments.

### Overview of OCFP

The OCFP Reference Architecture provides a standardized approach with the following benefits:
- Consistent deployment patterns across different IaaS providers
- Pre-defined integration points for databases, blobstores, and other services
- Automated runtime configuration management
- Standardized monitoring, logging, and metrics collection

#### OCFP Features

To enable OCFP support, add the `ocfp` feature to your environment:

```yaml
kit:
  name: bosh
  version: 3.0.5
  iaas: vsphere  # or other IaaS provider
  features:
    - ocfp
```

When the `ocfp` feature is enabled, it brings in several related features:

- **`+ocfp-ext-db`**: Integration with external databases configured via Vault, unless the `internal-db` feature is listed
- **`s3-blobstore` or `minio-blobstore`**: External blobstore integration
- **Runtime configs**: Specialized runtime configs for metrics, logging, and tooling

#### OCFP Workflow

The OCFP workflow follows this pattern:

1. **Terraform**: Infrastructure is provisioned via Terraform, which stores values in Vault
   - `secret/tf/{tf-env-path}/dbs/{bosh,credhub,uaa}`

2. **Database Initialization**: External databases are provisioned and credentials stored in Vault
   - `secret/{env-path}/db/{bosh,credhub,uaa}:{hostname,ca,...}`

3. **Environment Initialization**: A Genesis environment file is generated based on Vault values
   - The file uses the `ocfp` feature, which reads the database details from Vault

4. **Deployment**: The BOSH director is deployed with OCFP-specific configurations

5. **Runtime Config Management**: OCFP-specific runtime configs are created and uploaded

#### OCFP Runtime Configs

The kit builds its runtime configs in its `runtime-config` hook, and the separate `ocfp-runtime-configs`, `ocfp-runtime-configs-syslog`, and `ocfp-runtime-configs-system-metrics` addons no longer exist. The post-deploy hook uploads the BOSH DNS runtime config after every deploy, and the `runtime-config` (`rc`) addon generates and uploads any of the four configs on demand:

- `dns`, the BOSH DNS configuration

- `ops-access`, the netop and sysop access configuration

- `toolbelt`, the troubleshooting tools for all VMs

- `syslog`, syslog forwarding for Linux VMs, and for Windows VMs when the director has Windows stemcells

For example, `genesis <env> do rc syslog -y` uploads the syslog config without prompting. The system metrics runtime config is no longer built by this kit, because it moved to the `system_metrics` build of the cf kit.

#### OCFP External Database Integration

This kit supports using external databases for the BOSH Director, UAA, and CredHub which have been provisioned externally.

The OCFP Reference Architecture approach to external database integration is:

1. **Terraform**: Computes values and places them in Vault at standardized paths:
   - `secret/tf/{tf-env-path}/dbs/{bosh,credhub,uaa}`

2. **Database Initialization**: The OCFP database initialization process:
   - Creates the necessary databases and users
   - Sets appropriate permissions
   - Stores connection information in Vault at:
     `secret/{env-path}/db/{bosh,credhub,uaa}:{hostname,ca,...}`

3. **Environment Initialization**: The environment file is generated with the `ocfp` feature and without `internal-db`, so the kit adds the `+ocfp-ext-db` virtual feature

4. **Deployment**: When deployed, the BOSH director connects to the external databases using information from Vault

By default, SSL encryption is used for database connections. The database CA certificates are stored at:
`secret/{env-path}/db/{bosh,credhub,uaa}:ca`

#### OCFP Management Environments

OCFP supports special management environments (named with `-mgmt` suffix) which are deployed as standalone BOSH directors via `bosh create-env`. These environments require:

```yaml
genesis:
  use_create_env: true
```

When the environment name ends with `-mgmt` and the `ocfp` feature is enabled, the kit will automatically add the `proto` feature (which triggers management BOSH deployment mode).

#### OCFP Multi-AZ / Multi-CPI Director Configuration

For a director that spans more than one independent CPI instance (for example, two independent PVE clusters treated as two availability zones), this kit supports declaring multiple named CPI entries for one director and mapping each OCFP availability zone to the CPI that serves it. The [PVE Multi-AZ lab walkthrough](../../clis/ocfp/docs/pve-e2e-lab-testing.md) (Phase 5.5) is the live-validated procedure for setting this up end to end; treat it as authoritative over this section for anything not covered here.

##### Declaring multiple named CPIs

`bosh-configs.director-cpi.cpis` and `bosh-configs.director-cpi.default` are a Genesis-core feature, not specific to this kit. When `bosh-configs.director-cpi.cpis` is present, Genesis uploads it **verbatim** as the director's cpi-config, bypassing this kit's `cpi-config` hook and its property defaults and name mapping entirely.

**Write property names in the CPI job spec's nested form, under `pve:`** (`pve.host`, `pve.node`, `pve.api_token`, ...), which is the shape the kit renders into the director manifest's own `properties.pve:` block. The CPI folds each nested `pve.<key>` into the flat `pve_<key>` it reads, so a flat `pve_host` or `pve_api_token` works too, and where an entry sets both forms the flat one wins. An unprefixed `host` is different, because it uploads without error and is silently ignored, like any other key outside `pve:`, `agent:`, and the `pve_` prefix. The CPI then runs that property on the director's job-level value, which usually surfaces later as VM create failures rather than an upload-time error.

This bites hardest on the multi-CPI path precisely because it is silent: the director's own manifest already carries working values under `properties.pve:`, so a per-AZ entry whose keys are misnamed does not fail -- it just never diverges from az1. Every VM lands on the first cluster while `az_map` reports the topology you asked for.

**Minimal-override rule:** set only the properties that genuinely differ per cluster -- typically `pve.host`, `pve.node`, `pve.vm_storage`/`pve.disk_storage`, and `pve.api_token`. Do **not** set `agent.mbus` or `pve.password` on an entry unless the value truly differs from the job-level configuration: an explicit empty string in an override **clears** the job-level value instead of inheriting it, and a cleared mbus breaks agent bootstrap (`registry-less agent requires non-empty mbus`) on every VM that entry serves. Also omit `pve_host_operator` from entries -- it is a kit-level param for the `create-env` operator-side API address, not a CPI job property, so it is ignored here.

```yaml
bosh-configs:
  director-cpi:
    name: <bloc>-<env>.pve.bosh.director   # keep the live cpi-config slot name -- renaming orphans existing VMs' recorded cpi association
    cpis:
    - name: <bloc>-<env>.pve.bosh           # az1
      type: pve
      properties:
        pve:
          host:         <az1-host>
          node:         <az1-node>
          vm_storage:   nfs-images
          disk_storage: nfs-images
          api_token:    ((/cpi-config/properties/pve-api-token-az1))
    - name: <bloc>-<env>.pve-az2.bosh       # az2
      type: pve
      properties:
        pve:
          host:         <az2-host>
          node:         <az2-node>
          vm_storage:   nfs-images
          disk_storage: nfs-images
          api_token:    ((/cpi-config/properties/pve-api-token-az2))
```

**A credential under `properties:` takes a single `(( vault "..." ))` call or an absolute `((/path))` reference, and nothing else.** Genesis resolves the block against the director's own CredHub, so a `(( vault ))` value is entombed there and arrives in the uploaded config as an absolute reference. Any other expression, such as `(( grab params.pve_api_token ))`, resolves to the credential itself, and so does a literal, so either one would be stored in the cpi config in plaintext. `genesis check` refuses them, and it also refuses an entry whose `type` is an expression, or a `cpis` list, entry, `properties`, or `pve:` block given as an expression, because it can't see the credentials inside. The post-deploy step checks the resolved entries again just before the upload. If a PVE entry still holds a credential that isn't an absolute reference, the step fails without uploading anything, and the director keeps its previous cpi config until the env file is fixed and redeployed. The example above refers to tokens that were set in the director's own CredHub beforehand, and a `(( vault "..." ))` call that names the token in vault works just as well.

##### Mapping AZs to CPIs: `az_map`

`bosh-configs.director-cpi.az_map` is this kit's own addition. It maps an OCFP availability-zone **key** to the name of the CPI entry that should serve it in the director's own cloud-config.

**The `az_map` key is the OCFP vault AZ key** -- the entry name under `secret/config/<bloc>/<scope>/net/azs/<key>` (for example `pvea`, `pved`) -- **not** the rendered AZ name. Cloud-config renders each AZ's `name` as `<env>-z<index>`, where `<index>` comes from that same vault entry's `index` field; the vault key and the rendered name are related but distinct, and the hook looks up `az_map` by the vault key only. An `az_map` key that does not match any available AZ -- most commonly a rendered `-zN` name used by mistake -- is a fatal config error: `cloud-config-director.pm` bails, naming the offending key(s) and listing the valid keys, rather than silently falling back to the default CPI.

```yaml
bosh-configs:
  director-cpi:
    az_map:
      pvea: <bloc>-<env>.pve.bosh        # az1 cluster -- explicit here, though it matches the default anyway
      pveb: <bloc>-<env>.pve.bosh
      pvec: <bloc>-<env>.pve.bosh
      pved: <bloc>-<env>.pve-az2.bosh    # az2 cluster
      pvee: <bloc>-<env>.pve-az2.bosh
      pvef: <bloc>-<env>.pve-az2.bosh
```

Resulting cloud-config `azs:` (vault keys `pvea`/`pved` render at indices 1/4 in this example):

```yaml
azs:
- name: <env>-z1
  cpi: <bloc>-<env>.pve.bosh
- name: <env>-z4
  cpi: <bloc>-<env>.pve-az2.bosh
```

**Fallback semantics:** `az_map` is optional and applies per AZ. Any AZ key absent from `az_map` -- including every AZ, when the key is omitted entirely -- falls back to the director's single-CPI-per-director default (today's behavior, unchanged). Existing single-CPI environments, which never declare this key, render byte-identical cloud-config to before this feature existed. An `az_map` key that matches no available AZ is a fatal config error, not a silent no-op (see above).

##### Operational notes

- Each named `type: pve` cpi-config entry dispatches to the same colocated `pve_cpi` job binary already installed on the director (dispatch is keyed by `type`, not `name`). No extra release or job colocation is required to add a second named CPI. See `bosh-proxmox-cpi-release`'s README for detail.
- A stemcell uploaded to one CPI is not automatically available on another. Upload with `--fix` against each named CPI (`bosh -e <alias> upload-stemcell <file> --fix`) after declaring the second CPI. On CPI releases below the per-request `context` override floor, uploads to every named CPI silently land on the first-listed cluster regardless of address -- verify placement against each cluster's own view (`pmx <context> pve node vm list`), not just `bosh stemcells`.
- BOSH resolves an instance's CPI from its current availability zone on every operation (deploy, cloud-check, resurrection). An AZ2 outage cannot affect AZ1's instances directly, but an AZ-scoped API outage can still take a fleet-wide `cloud-check` down if the persistent-disk scan cannot reach the unreachable cluster.
- Moving an already-deployed instance's `azs:` across two independent PVE clusters, with an existing persistent disk, succeeds without error but orphans the disk: BOSH's agent-level disk migration only works when the old and new disk are attachable to the same VM, which is never true across two clusters with no shared storage/API path. Treat an AZ reassignment as a new instance group (blue/green) and migrate data out-of-band instead.

#### Legacy External Database Support

To use an external Postgres database, activate the `external-db-postgres`feature.

To use an external MySQL database, activate the `external-db-mysql` feature.

When using either of these features, the following parameters are required:

  - `external_db_host` - The hostname of the database for the BOSH Director, CredHub, and UAA to connect to.
  - `external_db_ca` - The CA certificate to use to verify the certificate served by the external database instance.

TLS is enabled by default for connecting to the external database. TLS can be disabled with the feature `external-db-no-tls`.

The database usernames and names can be customized with the following
parameters:

  - `bosh_db_user` - The username that the BOSH Director authenticates to the database with.
    *Default:* `bosh_user`
  - `credhub_db_user` - The username that CredHub authenticates to the database with.
    *Default:* `credhub_user`
  - `uaa_db_user` - The username that UAA authenticates to the database with.
    *Default:* `uaa_user`.
  - `bosh_db_name` - The name of the database that BOSH will connect to. 
    *Default:* `bosh`.
  - `credhub_db_name` - The name of the database that CredHub will connect to.
    *Default:* `credhub`.
  - `uaa_db_name` - The name of the database that UAA will connect to.
    *Default:* `uaa`.

### Compile Releases from Source: `source-release`

BOSH Genesis Kit v2.0.0 improves the deployment experience by using compiled releases, significantly speeding it up.  However, you may need to compile from source, especially if you're trying to include an upstream fix that isn't available in precompiled form yet.  To do this, use the `source-release` feature for the default source releases, and if you need a specific release, override it in your environment YAML file.

### Ubuntu Resolute Stemcells: `resolute`

The kit deploys the director on ubuntu-noble stemcells and noble-compiled releases unless we ask for something else. Adding the `resolute` feature moves the director onto ubuntu-resolute instead.

```yaml
kit:
  features:
  - resolute
```

The feature loads `bosh-deployment/misc/use-compiled-resolute-releases.yml` after the noble-compiled release files, so the resolute builds of bosh, bpm, uaa, credhub, and backup-and-restore-sdk (when `bbr` is on) replace the noble ones. Upstream compiles those builds against ubuntu-resolute 1.119. A parent director only uses compiled packages on a stemcell with the same major version, so a director-deployed BOSH needs a 1.x resolute stemcell, such as 1.97 or 1.119. On a 0.x stemcell, such as the 0.184 that earlier kit releases were compiled for, the deploy fails, because a compiled release carries no source for the parent to compile. A `create-env` BOSH does not check, but we keep it on a 1.x stemcell as well. The kit then removes the garden-runc release that file would otherwise add, along with backup-and-restore-sdk when `bbr` is off, so a resolute director carries no release it does not use. Every other release the kit adds, such as os-conf, bosh-dns, node-exporter, openbao, and the CPI, is not stemcell-compiled and needs no change.

How the stemcell changes depends on how the director is deployed.

- On a director-deployed BOSH, the feature sets the `os` of the director's stemcell to `ubuntu-resolute`. The `stemcell_version` param still selects the version, and defaults to `latest`. We upload the stemcell to the parent director first.

- On a `create-env` BOSH, the stemcell for PVE comes from the `stemcell_url` and `stemcell_sha1` params, so we point them at a 1.x resolute stemcell ourselves, such as the 1.97 `bosh-openstack-kvm-ubuntu-resolute` tarball. For the other IaaSes the feature also loads the matching `bosh-deployment/<iaas>/use-resolute.yml`, which pins the resolute stemcell for that CPI. Upstream pins 1.119 for every IaaS except STACKIT, where it still names 0.148, so the kit pins the STACKIT file to the 1.97 openstack-kvm stemcell itself.

The feature cannot be combined with `source-releases`, since source releases are compiled on the director for whatever stemcell it runs, while `resolute` pins prebuilt tarballs. It is also not supported on `warden`, whose bosh-lite releases are pinned per stemcell.

The runtime config addons (bosh-dns, syslog, and toolbelt) always include ubuntu-resolute, whether or not the feature is on. They only match resolute VMs, so noble and jammy deployments are unaffected.

### Ubuntu Jammy Stemcells: `use-jammy`

Directors that are not ready to move to ubuntu-noble can stay on ubuntu-jammy by adding the `use-jammy` feature. It works for both classic and `ocfp` environments.

```yaml
kit:
  features:
  - use-jammy
```

- On a director-deployed BOSH, the feature sets the `os` of the director's stemcell to `ubuntu-jammy`. The `stemcell_version` param still selects the version, and defaults to `latest`.

- On a `create-env` BOSH, the feature loads the matching `bosh-deployment/<iaas>/use-jammy.yml`, which pins the jammy stemcell for that CPI. PVE takes its stemcell from the `stemcell_url` and `stemcell_sha1` params, so there we point them at a jammy stemcell ourselves.

The feature only changes the stemcell. The bosh, bpm, uaa, and credhub tarballs stay compiled for noble, so we either verify they run on jammy or add `source-releases` to compile them on the director. The feature cannot be combined with `resolute`, because each one pins the director to a different stemcell.

## Additional Features

### Disable Operator Access: `skip-op-users`

By default, netops and sysops users are added to the bosh director so that operators can SSH into the instance in case of a problem.  If this violates security protocols, it can be disables via this feature.  Keep in mind that disabling it can mean that you could potentially be locked out of your BOSH director and lose all access to its deployments, with the only remedy being to delete them from the Cloud Infrastructure provider.

### Vault on Credhub: `vault-credhub-proxy`

To enable communication with the BOSH internal credhub using [safe](https://github.com/cloudfoundry-community/safe), activate the `vault-credhub-proxy` feature.

This will activate the `vault-proxy-login` addon. This addon will create and auth to a `safe target` pointing at this proxy. Please note that this proxy does not support every safe function. It does support basic functionality making credhub management a bit easier.

### Colocated OpenBao Server: `openbao`

The `openbao` feature colocates an [OpenBao](https://openbao.org/) server (the
open-source Vault fork) on the BOSH director VM, using the
[openbao-boshrelease](https://github.com/cloudfoundry-community/openbao-boshrelease).
This gives an environment a secrets store without a separate deployment — most
useful for management (`create-env`) directors that anchor a bloc, where it can
serve as the Genesis secrets provider for everything the bloc deploys.

This feature is opt-in. Add `openbao` to the feature list:

```yaml
kit:
  features:
    - openbao
```

Parameters:

- `openbao_port` - the HTTPS listener port on the director's `static_ip`
  (default: `8200`)

- `openbao_ui` - enable the OpenBao web UI (default: `false`)

- `openbao_seal` - how OpenBao is unsealed, either `static` or `shamir`. A static seal unseals the server automatically from a key that the kit generates and keeps in the deploying vault. A Shamir seal keeps manual unsealing with five key shares and a threshold of three. When the parameter is missing, the kit defaults to `static` only when it can prove the environment is new, which means the deploying vault answered and holds no exodus data for the environment. Every other environment renders `shamir` and fails `genesis check` until it sets this parameter, so that an existing server is never moved to a static seal by accident. `genesis new` doesn't write the parameter, so we set it by hand.

- `openbao_seal_static_disabled` - set to `true` with `openbao_seal: static` only while migrating a static server back to Shamir (default: `false`)

Details:

- The kit pins openbao-boshrelease 0.5.1, which ships OpenBao 2.7.4. The base
  openbao addon sets `openbao.seal.type: shamir`, so the server unseals with
  Shamir key shares, and `openbao_seal: static` replaces that with the static
  seal, which unseals from a key instead.

- The server listens at `https://<params.static_ip>:<openbao_port>`, with TLS
  certificates generated by the kit under
  `secret/<env-path>/bosh/openbao/{ca,server}` (the server certificate carries
  the static IP as a SAN).

- Storage is single-node Raft on the director's persistent disk
  (`/var/vcap/store/openbao/raft`). The process is managed by monit wrapping
  bpm, like the other director jobs.

- After the first deploy, the server is up but **uninitialized**. Run `genesis <env> do openbao-init` to initialize it. With a Shamir seal, that creates five key shares with a threshold of three, and the addon also stores a copy of the shares in-cluster at `secret/vault/seal/keys`, which is the `safe` auto-unseal convention path. With a static seal, it creates five recovery keys with a threshold of three, which can't decrypt anything but do authorize `generate-root`, recovery-key rotation, and a migration back to Shamir. Either way, the keys and the initial root token are printed exactly once for operator capture and backed up to the deploying vault at `<secrets_base>/openbao/seal/keys` and `<secrets_base>/openbao/root_token`, and they are never written to the director VM. If either path already holds keys from an earlier server, the addon first copies each one to the same path with a UTC timestamp suffix and verifies the copy by SHA-256, and it doesn't initialize unless every copy matches.

- With a Shamir seal, OpenBao seals whenever the process or VM restarts. Run `genesis <env> do openbao-unseal` to bring it back, and it uses the seal-key backup in the deploying vault automatically when that is available.

- With a static seal, OpenBao unseals itself when it starts. The key lives at `<secrets_base>/openbao/seal/static`, where `genesis add-secrets` generates it once as 64 lowercase hex characters. The key is marked `fixed`, so `rotate-secrets` never replaces it, and the check hook fails a deploy whose stored key is malformed or has surrounding whitespace, without printing it. OpenBao 2.7.1 doesn't trim a key file, so a key written with `echo` keeps the server sealed with `unknown encoding for AES-256 key`. Whenever we write a key by hand, we use `printf %s` instead. A sealed static server is a fault, and sealing one during an incident lasts only until the next restart, so the runbook tells us to stop the job as well.

- A static seal needs openbao-boshrelease 0.4.0 or later. The kit still pins 0.3.1, so for now an environment that uses a static seal sets the 0.4.0 release under `releases:` in its environment file. After every deploy, the post-deploy step `openbao-seal-type` compares the seal type the server reports with `openbao_seal` and reports a mismatch.

- The `openbao-rotate-seal-key` addon rotates the static key from n-1 to n, keeping the outgoing key and its id at `<secrets_base>/openbao/seal/static-previous` until the server has restarted on the new key.

- The exodus data records `openbao_url` and the CA certificate for downstream consumers. It also records `openbao_seal`, the mode the deploy rendered, and the kit keeps that mode when the parameter is missing. After a deploy that leaves a static server unsealed, the post-deploy step records `openbao_static_key_id`, the id of the key the server runs on. The check hook fails a later deploy whose stored key derives to a different id. Before any id is recorded, the hook instead requires a verified escrow of the current key, which the `openbao-rotate-seal-key escrow` action records at `<secrets_base>/openbao/seal/escrow`. A pending seal migration passes the post-deploy step only when `openbao_seal` is set in the environment file.

- **Port conflict**: `openbao` and `vault-credhub-proxy` both bind port 8200
  on the director. The kit refuses the combination unless `openbao_port` is
  moved to a different port.

See `docs/openbao-operations.md` in this kit for the full operations runbook. It covers init custody rules, unseal, seal, rekey, root-token rotation, backup and restore, and disaster recovery, along with static seal mode, its key custody table, the migration from Shamir to static and back, and key rotation.

### BOSH Backup and Restore: `bbr`

The `bbr` feature prepares the director to be backed up by [BOSH Backup and Restore](https://github.com/cloudfoundry/bosh-backup-and-restore). It applies the vendored `bosh-deployment/bbr.yml` ops file, which adds the `backup-and-restore-sdk` release and colocates that release's `database-backup-restorer` job on the director. The feature also adds a dedicated `bbr` SSH account, and the kit generates that account's key pair and keeps it in vault.

This feature is opt-in, and it takes no parameters. Add `bbr` to the feature list:

```yaml
kit:
  features:
    - bbr
```

Details:

- The base manifest already carries the `bbr-uaadb` and `bbr-credhubdb` jobs that UAA and CredHub ship for exactly this purpose. Both of them shell out to `database-backup-restorer`, so until you turn this feature on, they have nothing to call, and a backup of the director fails.

- bbr reaches the director over SSH. Upstream borrows the jumpbox account for that, but `overlay/addons/op-users.yml` replaces the whole user list with `netop` and `sysop`, so the jumpbox account is gone by the time the manifest is finished. This feature adds a `bbr` account of its own instead. Every account that os-conf's `user_add` job creates lands in the `bosh_sudoers` group, and that group carries the passwordless sudo that the backup and restore scripts need.

- Genesis generates the key pair as an ordinary kit credential, and it lands at `<secrets_base>/bbr/ssh`, with the private half stored under `private` and the public half under `public`. In a bloc whose secrets live under `secret/<bloc>/<env>/bosh/`, an operator reads the private key back with `safe get secret/<bloc>/<env>/bosh/bbr/ssh:private`.

- The exodus data records `bbr_enabled`, `bbr_ssh_username`, and `bbr_ssh_private_key`. A downstream environment can then pick the credential up on its own, without an operator copying it by hand, and the case we have in mind is a SHIELD deployment that uses the `bbr-director` plugin.

- The feature composes with `skip-op-users` as well. Neither `jumpbox-user.yml` nor `op-users.yml` is in the merge in that case, so the kit pulls in the `os-conf` release itself, and `bbr` ends up as the only account on the director. Weigh that before combining the two, because `skip-op-users` exists to keep operators off the VM, and the `bbr` account still carries passwordless sudo. Whoever holds the private key holds root on the director.

#### Interaction with the director's internal database

Every deployment that uses none of the `external-db-*` features keeps the `bosh`, `uaa`, and `credhub` databases together in a single PostgreSQL server, and so does every OCFP environment that asks for `internal-db`. That server is the one the `postgres` job runs on `127.0.0.1:5432`. The `bbr-uaadb` and `bbr-credhubdb` jobs point at it as the `postgres` superuser, and `database-backup-restorer` dumps it from there. Two consequences are worth knowing before you rely on the backups.

The first is a version pairing that nothing in the manifest checks. The SDK ships client binaries for a fixed set of server versions, and the README of the pinned release lists PostgreSQL 15, 16, 17, and 18. The vendored ops file pins `backup-and-restore-sdk` at 1.20.11, and `bosh-deployment/bosh.yml` pins the BOSH release at 284.0.0, whose `postgres` job runs PostgreSQL 15. It still carries the `postgres-13` package, but only so that its pre-start can upgrade an older data directory to 15. The pairing therefore holds as the kit stands today. SDK 1.20.11 has no PostgreSQL 13 client, so a director that runs PostgreSQL 13 needs its data upgraded to 15 before its backups work again. Recheck it whenever either pin moves, because a mismatch never shows up in a rendered manifest. It surfaces as a dump failure the first time somebody runs a backup.

The second is that a restore rewrites the databases in place, in that same server. Since all three databases share it, treat the artifacts that bbr produces for one director as a set, and restore them together. Restoring UAA or CredHub on their own, against a director whose `bosh` database has since moved on, leaves the three out of step with each other.

### Backing Blacksmith: `blacksmith-integration`

To enable blacksmith use of this BOSH director for deploying services activate the `blacksmith-integration` feature. This will add a 'blacksmith' user that only has permissions to interact with its own deployments and upload releases and stemcells and expose it via exodus data to the blacksmith kit.

The `blacksmith-integration` addon creates a `blacksmith_credhub` UAA client that the Blacksmith broker uses to clean up CredHub credentials when service instances are deprovisioned. The client can find, read, and delete any credential on the director's CredHub. Because CredHub on the director runs with access control lists disabled and cannot scope the client to a specific path, the Blacksmith broker's code guards are what limit the client to the service credentials it manages.

The addon publishes four exodus keys for the broker to use. `blacksmith_credhub_client_id` holds the client identifier, `blacksmith_credhub_client_secret` holds the generated secret from the vault, `blacksmith_credhub_ca_cert` carries the CredHub CA certificate, and `blacksmith_credhub_director_name` holds the director name.

An existing BOSH director requires `genesis add-secrets` before its next deploy to create the new vault credential. The subsequent director deploy will then create the `blacksmith_credhub` UAA client using that secret.

### Reading the Director from a Bloc: `bloc-worker-integration`

The `bloc-worker-integration` feature gives the bloc worker its own read-only access to this director. It creates a `bloc_worker` UAA client with the `client_credentials` grant, an empty scope, and the single authority `bosh.read`, so the worker can look at the director and can never change it. The client is separate from the admin client and from the `prometheus` client, and its secret is generated at `users/bloc-worker:password` under the environment's vault base.

Under the `ocfp` feature the addon is part of the feature, so we do not list `bloc-worker-integration` ourselves, and the blueprint warns if we do. A director that does not use `ocfp` turns it on by listing the feature.

The addon publishes four exodus keys, and `ocfp bosh access` reads them by these names. `uaa_url` holds the director's UAA address on port 8443, `uaa_ca_cert` carries the director CA certificate, `bloc_worker_client_id` holds `bloc_worker`, and `bloc_worker_client_secret` holds the generated secret from the vault.

With the director's `bosh.read` scope the client can list deployments, read a deployment's manifest, list its VMs and instances (including `format=full`, which starts a task that the client may then read), list and read tasks with `type=event`, `type=result`, or `type=none` output, list events, and read releases, stemcells, and configs. Three things need more than `bosh.read`, and the addon does not widen the scope for them. Reading a single event by its id, `GET /events/:id`, needs `bosh.admin`, so the worker lists events instead. Task output of type `debug` or `cpi`, which is also what a request without a type returns, needs `bosh.admin`, so the worker always passes the type. Listing a deployment's variables, `GET /deployments/:name/variables`, needs `bosh.admin` as well.

An existing BOSH director requires `genesis add-secrets` before its next deploy to create the new vault credential. The next director deploy then creates the `bloc_worker` UAA client with that secret.

### Prometheus Integration: `node-exporter`

To add the node exporter for integration with Prometheus, add the `node-exporter` feature.  This is only needed when using `proto` features, as it is normally integrated via the runtime config.  There are no parameters needed for this feature.

### Director Load Balancer: `bosh-lb`

The `bosh-lb` feature attaches the director VM to a load balancer through a VM extension in the cloud config of the director that deploys it. The extension is named `bosh-lb` by default, and `params.bosh_lb_vm_ext` names a different one. The kit does not create the extension, so the cloud config has to define it before we deploy. A create-env BOSH has no cloud config, so the blueprint refuses the feature there.

### Trust Parent BOSH: `trust-parent-bosh`

Adds the parent (management) BOSH director's CA certificate to the trusted certificates list for all VMs deployed by this child BOSH director. This enables secure communication between child-deployed VMs and the parent BOSH that deployed this director.

- **Applicability**: Only for non-create-env (child) BOSH deployments. The blueprint refuses the feature on a create-env BOSH, which has no parent director.
- **Auto-enabled**: For OCFP OCF environments
- **Required Parameter**: `genesis.bosh_env` (the name of the parent BOSH environment)
- **Exodus Dependency**: Reads `ca_cert` from the parent director's exodus data, and `genesis <env> check` warns when it is missing
- **Combines with `trusted_certs`**: The parent CA comes first in the bundle, followed by any certificates set in `params.trusted_certs`

When using this feature with non-OCFP deployments, you must specify the parent BOSH environment name:

```yaml
kit:
  features:
    - trust-parent-bosh

genesis:
  bosh_env: us-west-1-mgmt
```

For OCFP OCF environments, this feature is automatically enabled and uses `genesis.bosh_env` to determine the parent BOSH environment.

### Trust BOSH: `trust-bosh`

Adds this director's own CA certificate (`<secrets_base>ssl/ca:certificate`) to the trusted certificates list for all VMs deployed by this director, so that those VMs trust the director, its UAA, and its CredHub.

- **Applicability**: Any BOSH, whether create-env or deployed by another director
- **Auto-enabled**: For OCFP environments, where the CA is added whenever it exists in Vault
- **Combines with `trusted_certs`**: The director CA comes first in the bundle, followed by any certificates set in `params.trusted_certs`
- **Combines with `trust-parent-bosh`**: When both features are on, the bundle holds the parent director CA, then this director's CA, then `params.trusted_certs`

```yaml
kit:
  features:
    - trust-bosh
```

## Customizing with Additional Features

### Features Provided by `bosh-deployment`

One of the advantages of using the upstream `bosh-deployment` Github repository is the availabilty of the ops files it provides.  This Genesis kit uses select components to form the base functionality, and further ops files to add selected features for best practices.  However, you can add the upstream ops files directly as features, and set any bosh variables that it uses in the env file under `bosh-variables:`

For example, if you wanted to add a second network, you could add the following to your environment file:

```yaml
kit:
  features:
     ...other features...
     bosh-deployment/misc/second-network
     
bosh-variables:
  second_internal_cidr: <value>
  second_internal_gw: <value>
  second_internal_ip: <value>
```

The feature is the path of the ops file, without the `.yml` extension.  The ops file will be applied in order they appear in the features list, so you may have to pick specific order to make sure it works, or is not further modified by latter features.

### Providing your Own Features

Beyond the built-in best practice features provided by the Genesis kit, and the upstream ops files, you can also create organization-specific ops file in your own.  If you would like to provide ops files for custom features, you can do so by adding them under:

```
./ops/<feature-name>.yml
```

and reference them in your environment file via:
```yaml
kit:
  features:
  - <feature-name>
```

Like the upstream ops file, the order of the features list may matter.  Also, if your feature name matches an internal feature name, the internal feature will be used.

# Post-Deploy Steps

After the director deploys, the kit's post-deploy hook applies the configuration the director needs before anything can be deployed against it:

- cpi-config upload

  Uploads the CPI config to the director itself. Retry with a redeploy.

- director cloud-config

  Generates and uploads the director's own cloud-config, and records the network layout in exodus. Retry with a redeploy.

- bosh-dns runtime config

  Uploads the bosh-dns runtime config. Retry with `genesis <env> do rc dns -y`.

- runtime-config releases

  Uploads the releases those runtime configs reference. Without them the first workload deployed against this director fails at task creation with `Release 'bosh-dns' doesn't exist`. Retry with a redeploy.

- stemcell upload

  Uploads the stemcell version the environment pins, for each pinned OS, unless the director already has it for every CPI it knows. A director-deployed BOSH pins a version through `stemcell_version`, which sets the version in the manifest's `stemcells` block. A `create-env` BOSH pins the stemcell it runs itself, and that exact URL is uploaded. On PVE that stemcell comes from `stemcell_url` and `stemcell_sha1`. On every other IaaS it's the stemcell vendored in the kit's `bosh-deployment` for that IaaS, so a `create-env` director there now gets that version rather than the newest one bosh.io lists. Bumping the vendored `bosh-deployment` changes which version that is. A version of `latest` is not a pin, and neither is a bosh.io download URL without `?v=`, since bosh.io serves its newest stemcell for it. When the stemcell URL refers to a `((variable))` that the manifest's `bosh-variables` don't set, the step can't tell which stemcell it pins, so it warns with the URL as written and uploads nothing in its place, not even the newest stemcell. Only when the environment pins no version does the step fall back to uploading the newest stemcell bosh.io lists, when the director has no usable stemcell, and the output says so. On a director with named CPIs, a stemcell counts as usable only when it's registered for every one of them. A pinned version that bosh.io doesn't list fails the step, and no other version is uploaded in its place. When bosh.io lists no stemcells at all for the OS, the step says that bosh.io's index may be unavailable rather than that the pin is wrong. A stemcell URL whose file name doesn't carry the stemcell's name and version, such as a custom file name, is uploaded again on every deploy. The bosh CLI asks the director whether it already holds a stemcell only when it knows the name and version, so the director downloads the whole tarball each time before it reports that it has it. A file name in one of the standard shapes, such as `bosh-stemcell-<version>-<infrastructure>-<os>.tgz`, avoids the download.

  Each pin is uploaded on its own, so a pin that fails, whether because bosh.io is unreachable or because the upload fails, doesn't stop the others. The step reports every failed pin together at the end. It also warns when `bosh-configs.stemcells.os` names a different OS from a pin, because Genesis and the upload-stemcells addon use that OS when none is named.

  When a pinned upload fails, the output gives the exact command that retries it, and so does the summary. A version pin is retried with `genesis <env> do upload-stemcells <os>@<version>`. A URL pin is retried with `genesis <env> bosh upload-stemcell --sha1 <sha1> <url>`, where a director deployed by another director adds `--self` after `bosh`. The command single-quotes a URL that holds a character the shell would act on, such as `?`, `&`, or a space, so it can be pasted as it is. When the step fails before it uploads anything, for example because the director can't be reached, it gives the retry command for every pin. While the environment pins a version, neither the step nor the usage text after the deploy offers `genesis <env> do upload-stemcells` without a version, because with no version the addon offers the newest stemcell first. An OS whose stemcell pins no exact version is named with `genesis <env> do upload-stemcells <os>@<version>`, where we fill in the version. When the step can't read the pins at all, it's retried with `genesis <env> deploy`.

  This step doesn't run when the cpi-config upload fails. A stemcell uploaded before the director has its cpi config is registered for the default CPI only, so no deployment that names a CPI can use it, and a later deployment that asks for `latest` resolves to it and fails its stemcell check. Retry a blocked stemcell upload with `genesis <env> deploy`, which uploads the cpi config first. Don't use `genesis <env> do upload-stemcells` for this, because the addon doesn't wait for the cpi config, and with no version it can upload the newest stemcell.

  On a director with named CPIs, the step warns about each stemcell that's registered for the default CPI only, or for only some of the CPIs. An upload made before the cpi config leaves such a stemcell behind, and so does adding a CPI to the cpi config later. A deployment that names a missing CPI can't use such a stemcell, and a deployment that asks for `latest` can resolve to it and fail. The step checks after its own uploads, so it never flags a stemcell that it has just uploaded or tried to upload. The warning gives the command that re-uploads the stemcell, `genesis <env> do upload-stemcells <os>@<version>`, which registers it for every CPI and leaves the deployments that use it alone. When the stemcell is registered for the default CPI alone and the director holds another stemcell of the same OS that every CPI can use, the warning also gives the command that deletes it, `genesis <env> bosh delete-stemcell <name>/<version>`, with `--self` after `bosh` for a director deployed by another director. The step never deletes a stemcell itself.

A step runs whether or not the steps before it succeeded, except where it depends on one of them. The bosh-dns runtime config waits for its release upload, and the stemcell upload waits for the cpi-config upload. A step that is held back this way is reported as blocked, together with the reason and its retry command. A failed or blocked step makes `genesis deploy` exit non-zero, and the output lists each one. The deployment itself is unaffected, because the director is up and its exodus data is recorded before these steps run, so a re-run of the deploy picks up where they left off.

Declining the interactive stemcell prompt is a choice, not a failure, and does not affect the exit code.

# Available Addons

- `alias` - Set up a local BOSH alias for this director. This reads the X.509 Certificate Authority Certificate from the vault, without bothering you for it, which can be quite handy.
  
- `login` - Authenticate to this director.  This sets up an alias in the process.  Administrator credentials are read from the vault automatically.
  
- `upload-stemcells` - Run through a nifty console wizard to choose the correct type (based on deployed CPI) and vintage (based on user selection) of stemcell, and automatically upload them to the new director.  This requires internet access, both from the jumpbox it gets executed on, and from the BOSH director itself.
  
  You can also specify one or more versions on the command line to skip the wizard, including specifying the latest minor version using the format of `<major>.latest`.  It will also take a `--fix` option to forcibly reinstall the stemcells.
  
      Usage: `genesis <env> do upload-stemcells -- <options> <arguments>
      
    Options:
      --dl               download the stemcell file to the local machine then
                         upload it.  This may be necessary if the BOSH director
                         does not have direct access to the internet.
      
    --fix              upload the stemcell even if its already uploaded
      
      --os <str>         use the os <str> (defaults to the OS the environment's
                         stemcells run, else ubuntu-noble)
      
      --light            use light stemcells instead of full ones
      
      --dry-run          provide details on the listed or selected stemcells, but
                         dont upload them to the director.
      
      Arguments: 
      <version> ...      specify one or more versions of default or last
                         specified #y{--os} option
      
      <os>@<version> ... specify one or more versions of the given OS
      
      <file> ...         specify one or more local stemcell file
      
                         Version, os@version, and files can be mixed in a single
                         call.  Will be interactive if no version is specified.
  
- `download-stemcells` - Similar to interface for `upload-stemcells`, it allows you to download a stemcell that can later be uploaded from an environment that doesn't have access to the internet via the upload-stemcells with the file as an argument. Same options as `upload-stemcells` except `--fix`, `--dl` and `--dry-run`

- `runtime-config` - Generates runtime configurations for the features
  provided by this BOSH genesis kit.  Specifically, enabling ops access and
  BOSH DNS.  The following features and parameters will be used to build these
  configurations:

  Features:
    - bosh-dns-healthcheck - turn on the BOSH DNS healthcheck.  This uses
      mutual TLS to ensure all the instances are healthy.

    - netop-access - turn on netop access to all VMs deployed by this BOSH via
      a 4096-bit SSH key

    - sysop-access - turn on `sysop` user access via password

  Parameters:
    - dns_cache - enable DNS caching (true by default)

    - dns_deployments_whitelist - a list of dns deployment names/patterns for
      which to enable BOSH DNS on.  It is required to list CF and CF App
      Autoscaler deployments, but others can be added.

    - syslog.custom_rule - free-form rsyslog rule text passed through to
      the syslog_forwarder (and syslog_forwarder_windows) properties as
      `syslog.custom_rule`.  Useful for site-specific log routing (filter
      by app name, tee to a second target, etc.) without having to fork
      the kit.  Multi-line rulesets are preserved verbatim; when unset
      the generated runtime config is unchanged.  Set it under
      `bosh-configs.runtime.syslog.params.custom_rule` in the env file,
      using a YAML multiline block scalar (`|-` recommended) so the
      rsyslog syntax survives intact:

      ```
      bosh-configs:
        runtime:
          syslog:
            params:
              custom_rule: |-
                if $programname == 'my-app' then {
                  action(type="omfwd" target="logs.example.com" port="514" protocol="tcp")
                  stop
                }
      ```

  This addon used to merge these configurations with the existing default
  runtime on the BOSH director, but they now use separate named runtime
  configs that are merged on deployment.  You can use the legacy behaviour by
  specifying `-d` in the `runtime-config` addon call if you wish.  To get a
  dry-run to see what would be uploaded you can specify `-n` to the call.

  NOTE:  If used previously, there may be remnants of the old runtime config
  in your existing default runtime config -- please remove these manually by
  downloading the config, editing it and uploading it again.

- `credhub-login` - Connect and authenticate to the Credhub server on this BOSH director.  This will configure the `~/.credhub/config.json` file with a token for continued access, but it does time out in about an hour.

- `vault-proxy-login` - If the `vault-credhub-proxy` feature is enabled, then this add-on is available to connect and authenticate the associated vault-credhub proxy process running on the BOSH director, and store the token in `~/.saferc` for continued access.

- `openbao-init` (alias `oi`) - If the `openbao` feature is enabled, initialize the colocated OpenBao server with five keys and a threshold of three. With a Shamir seal they are unseal keys, and with a static seal they are recovery keys. Prints the keys and initial root token exactly once for operator capture and backs them up to the deploying vault. Run this once, right after the first deploy. Capture rules: run under `umask 077`; if logging, use `script(1)` to a `0600` file — never a tmux pane, never `/tmp`.

- `openbao-unseal` (alias `ou`) - Unseal the colocated OpenBao server after a restart or recreate. Uses the seal-key backup in the deploying vault automatically when available, and prompts for keys otherwise. With a static seal, it explains that a sealed server is a fault and points to a job restart first. It offers the recovery keys only for a server that was sealed by hand, and only after confirmation.

- `openbao-seal` (alias `os`) - Seal the colocated OpenBao server immediately (incident response). Everything it serves becomes unavailable until unsealed.

- `openbao-status` (alias `ost`) - Report the colocated OpenBao server's health, availability, and seal state, including the seal type, whether it matches `openbao_seal`, and whether a seal migration is pending.

- `openbao-rotate-seal-key` (alias `ork`) - Rotate the static seal key. `start --escrow-target <safe target>` keeps the current key and its id at `openbao/seal/static-previous`, generates a new key, and escrows both to the named vault, checked by SHA-256. `finish` removes the previous key, but only after a deploy has rendered both keys, the server is unsealed on the new key, and the new key has a verified escrow. The `--yes` flag answers the confirmation prompt, and it skips no check. `escrow --escrow-target <safe target>` copies the current key, and the previous one during a rotation, to the escrow vault and records the verified escrow, which a migration from Shamir needs before its first deploy. `repair-id` rewrites the stored id of the previous key. The escrow target must be a different vault, compared by URL and by `sys/health` cluster id rather than by name. No key is printed.

- `openbao-target` (alias `ot`) - Create a `safe` target for the colocated OpenBao server and authenticate with the given auth method (default `token`).

- `print-env` - Outputs shell environment variables needed to connect to this BOSH director. Can be used with `eval $(genesis <env> do print-env)` to set up your shell environment.

  ```
  Options:
    --bosh             print only the BOSH environment variables (BOSH_*)
    --credhub          print only the CredHub environment variables (CREDHUB_*)
    --ssh              print the script needed to connect to the BOSH director via SSH
    --key-path <path>  specify the path of the SSH key to be created
    --with-proxy       include BOSH_ALL_PROXY setup for using socks5 proxy
  ```

  If no options are specified, all environment variables will be printed.

- `resurrection` or `easter` - Controls the BOSH Resurrector, which automatically tries to recover VMs in a failed state:
  
  ```
  Options:
    on      Enable the Resurrector (default)
    off     Disable the Resurrector
    status  Show current Resurrector status
  ```

# Examples

Deploying BOSH director to vSphere

```yaml
---
kit:
  name:    bosh
  version: 2.0.0
  iaas:    vsphere

genesis:
  env: acme-us-east-1-prod
  bosh_env: acme-us-east-1-mngt

params:
  static_ip: 10.0.134.4

  # vSphere
  vsphere_ip:         10.0.0.254
  vsphere_datacenter: prod-esx-01
  vsphere_clusters:
    - cf1

  vsphere_ephemeral_datastores:
    - vol20
    - vol21
    - vol22
    - vol23

  vsphere_persistent_datastores:
    - san1
    - san3
```


# History

Version 1.0.0 was the first version to support Genesis 2.6 hooks for addon scripts and `genesis info`.

Version 2.0.0 was refactored to make use of the upstream bosh-deployment repository.

[1]: https://bosh.io/docs/cli-v2-install/#additional-dependencies
