package Genesis::Hook::Blueprint::BOSH v5.0.0;

use v5.20;    # Genesis min perl version is 5.20
use warnings;

# Only needed for development
BEGIN { push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME} . '/.genesis/lib' }
use parent qw(Genesis::Hook::Blueprint);

use Genesis qw/bail info warning error in_array new_enough/;

# init - Initialize the hook {{{
sub init {
	my $class = shift;
	my $obj   = $class->SUPER::init(@_);
	$obj->check_minimum_genesis_version('3.1.0-rc.9');
	return $obj;
}

# }}}

# perform - Main hook execution {{{
sub perform {
	my ($self) = @_;

	$self->add_files(
		qw(
		  bosh-deployment/bosh.yml
		  bosh-deployment/uaa.yml
		  bosh-deployment/credhub.yml
		  bosh-deployment/misc/dns.yml
		  bosh-deployment/misc/ntp.yml
		  bosh-deployment/misc/proxy.yml
		  bosh-deployment/misc/trusted-certs.yml
		)
	);

	# NOTE: This is until bosh-deployment is upgraded:
	$self->add_files("overlay/nats2.yml");

	# Local divergence from vendored bosh-deployment/bosh.yml (kept as an
	# overlay so upstream syncs cannot silently revert it):
	$self->add_files("overlay/nats-advertise.yml");
	my @valid_features = $self->want_feature('ocfp') ? qw(
		+proto skip-op-users vault-credhub-proxy external-db-no-tls okta
		s3-blobstore iam-instance-profile s3-blobstore-iam-instance-profile
		minio-blobstore node-exporter source-releases resolute use-jammy
		bosh-metrics bosh-lb bosh-dns-healthcheck ocfp openbao bbr
		pve-external-blobstore pve-userpass-auth pve-ha-dlb pve-storage-sets
	) : qw(
		+proto skip-op-users vault-credhub-proxy external-db-no-tls okta
		s3-blobstore iam-instance-profile s3-blobstore-iam-instance-profile
		minio-blobstore node-exporter source-releases resolute use-jammy trust-blacksmith-ca
		blacksmith-integration doomsday-integration bloc-worker-integration
		bosh-metrics bosh-lb bosh-dns-healthcheck netop-access sysop-access openbao bbr trust-parent-bosh
		trust-bosh
		pve-external-blobstore pve-userpass-auth pve-ha-dlb pve-storage-sets
	);

	my @ocfp_included_features = qw(
		trust-blacksmith-ca trust-parent-bosh trust-bosh
		blacksmith-integration doomsday-integration bloc-worker-integration
		netop-access sysop-access toolbelt
	);


	# Features pre-check: Check for ops features
	my ( @features, $db, $abort, $warn ) = ();
	for my $feature ( $self->features ) {
		if (
			$feature =~ /^(aws|azure|google|openstack|pve|stackit|vsphere|warden)$/
			&& !$self->want_feature('ocfp')
			&& $feature eq do { my $i = $self->iaas // ''; $i eq 'gcp' ? 'google' : $i }
		) {
			# A classic env may still name its IaaS as a feature; Genesis
			# derives the IaaS from it when kit.iaas is not set.  The IaaS
			# baseline below adds the CPI files, so the feature itself is a
			# no-op.  Nudge the operator towards #c{kit.iaas}.
			$warn = 1;
			warning(
				"Naming the IaaS as the #c{%s} feature is deprecated.  Set " .
				"#c{kit.iaas: %s} in your environment file instead.",
				$feature, $feature
			);
			push @features, $feature;

		} elsif ( $feature =~ /^(aws|azure|google|openstack|pve|stackit|vsphere|warden)(?:-(cpi|init))?$/ ) {
			# The -cpi and -init forms, and an IaaS feature in an OCFP env or
			# one that disagrees with kit.iaas, are no longer supported; the
			# canonical entry point is #c{kit.iaas}.  Bail with actionable
			# guidance so no env file silently limps along with a stale
			# features: entry.
			$abort = 1;
			error(
				"The #c{%s} feature is no longer supported.  Set " .
				"#c{kit.iaas: %s} in your environment file instead.",
				$feature, $1
			);
		}
		elsif ( $feature =~ /^external-db(?:|-(mysql|postgres))$/ ) {
			if ($db) {
				$abort = 1;
				error(
					"The #c{%s} feature cannot be used because #c{%s} is already " .
					"selected as the database.",
					$feature, $db
				);

			} elsif ( $self->is_ocfp ) {
				$abort = 1;
				error(
					"The #c{%s} feature cannot be used in an OCFP environment, as the " .
					"database configuration is part of the OCFP specification.",
					$feature
				);

			} else {
				$db = $feature;
				push @features, $feature;
			}

		} elsif ( $feature eq 'shield' ) {
			$warn = 1;
			warning(
				"The #c{shield} feature is no longer supported.  Instead, please add ".
				"the shield agent to your runtime configuration."
			);

		} elsif ( $feature eq 'external-db-ca' ) {
			$warn = 1;
			warning(
				"The functionality contained within the 'external-db-ca' has become ".
				"mandatory and has therefore been merged into the base kits ".
				"#c{external-db-postgres} and #c{external-db-mysql}. You can remove ".
				"the 'external-db-ca' feature without any changes occurring."
			);

		} elsif ( $feature =~ /^(proxy|credhub|registry)$/ ) {
			$warn = 1;
			warning(
				"You no longer need to explicitly specify the #c{%s} feature.  If you ".
				"remove it, everything will still work as expected."
			);

		} elsif ($self->want_feature('ocfp') && in_array($feature, @ocfp_included_features)) {
			# these are now included as part of the ocfp feature
			$warn = 1;
			warning(
				"The #c{%s} feature is now included as part of the ocfp feature, ".
				"and can be removed from your features list.",
				$feature
			);

		} elsif ( in_array( $feature, @valid_features)) {
			push @features, $feature;

		} elsif ( $feature =~ /^\+/ ) {

			# virtual feature dynamically created based on other features/params
			push @features, $feature;
		}
		elsif ( $feature =~ /^bosh-deployment\/.*/ ) {
			if ( in_array( $feature, $self->{files} ) ) {
				# This doesn't work because we haven't processed the features yet
				warning(
					"%s is already included in the base manifest, and should not be " .
					"listed in the features list.",
					$feature
				);
				next;
			}
			if ( $self->kit_has_file("${feature}.yml") ) {
				push @features, $feature;

			} else {
				$abort = 1;
				error(
					"#c{%s} is not an upstream operation -- see bosh-deployment for " .
					"valid operations.",
					$feature
				);
			}
		}
		elsif ( -f $self->env->path("ops/${feature}.yml") ) {
			push @features, $feature;

		} else {
			$abort = 1;
			error(
				"The #c{%s} feature is invalid. See the manual for list of valid " . "features.",
				$feature
			);
		}
	}

	my $iaas = $self->iaas;
	$iaas = 'google' if defined($iaas) && $iaas eq 'gcp';

	# openbao and vault-credhub-proxy both bind the director address on
	# port 8200 by default; the combination only works if the OpenBao
	# listener is moved off 8200 via params.openbao_port.
	if ( in_array( 'openbao', @features ) && in_array( 'vault-credhub-proxy', @features ) ) {
		my $openbao_port = $self->env->lookup( 'params.openbao_port', 8200 );
		if ( $openbao_port == 8200 ) {
			$abort = 1;
			error(
				"The #c{openbao} and #c{vault-credhub-proxy} features both bind port " .
				"8200 on the director.  Remove one of them, or set " .
				"#c{params.openbao_port} to a different port."
			);
		}
	}

	# Check validity of given features
	unless ( defined($iaas) ) {
		$abort = 1;
		error(
			"No specified IaaS feature for this environment, expecting one of: aws, ".
			"azure, google, openstack, pve, stackit, vsphere or warden.  Please specify this in the ".
			"#c{kit.iaas} section of your environment file."
		);
	}

	info(
		"Update your #C{%s} file to remove these warnings.\n", $self->relative_env_path
	) if $warn;

	bail(
		"#R{Cannot continue} - fix your #C{%s} file to resolve these issues.",
		$self->relative_env_path
	) if $abort;

	# Replace given features with the currated list
	$self->set_features(@features);

	$self->add_files('overlay/base-proto.yml') if $self->is_create_env;
	$self->add_files(qw(
		overlay/base.yml
		overlay/addons/prometheus-integration.yml
		overlay/upstream_version.yml
		overlay/addons/credhub.yml
	));

	# use source-releases instead of compiled releases
	$self->add_files(qw(
		bosh-deployment/misc/source-releases/bosh.yml
		bosh-deployment/misc/source-releases/credhub.yml
		bosh-deployment/misc/source-releases/uaa.yml
	)) if $self->want_feature('source-releases');

	$self->add_files(qw(
		bosh-deployment/jumpbox-user.yml
		overlay/addons/op-users.yml
	)) unless $self->want_feature('skip-op-users');

	# Process the IaaS to set a baseline
	if ( $iaas eq "warden" ) {
		bail("BOSH Warden CPI can not be deployed as a proto-BOSH") if $self->is_create_env;
		$self->add_files(qw(
			bosh-deployment/bosh-lite.yml
			overlay/cpis/warden.yml
			overlay/no-proto.yml
		));

	} elsif ( $iaas =~ /^(aws|azure|google|openstack|pve|stackit|vsphere)$/ ) {
		my $cpi = ( $iaas eq 'google' ) ? 'gcp' : $iaas;
		if ( $self->kit_has_file("overlay/cpis/${cpi}-base.yml") ) {

			# The kit's own base file wins over a vendored cpi.yml: the
			# overlay/cpis/${cpi}.yml and -proto.yml files are written against
			# its variable names, which bosh-deployment's version (stackit
			# since the 2026-10 sync) does not share.
			$self->add_files("overlay/cpis/${cpi}-base.yml");

		} elsif ( $self->kit_has_file("bosh-deployment/${cpi}/cpi.yml") ) {
			$self->add_files("bosh-deployment/${cpi}/cpi.yml");

		} else {
			bail(
				"Cannot find the cpi file for %s in the kit.  Please ensure you have " .
				"the correct kit for your IaaS.",
				$cpi
			);
		}
		$self->add_files("overlay/cpis/${cpi}.yml");
		$self->add_files("bosh-deployment/${cpi}/use-managed-disks.yml")   if $cpi eq 'azure';
		$self->add_files("bosh-deployment/openstack/boot-from-volume.yml") if $cpi eq 'openstack';
		$self->add_files(
			( $self->is_create_env )
			? "overlay/cpis/${cpi}-proto.yml"
			: "overlay/no-proto.yml"
		);
	}

	# Ubuntu jammy stemcells (opt-in; pins the director back from the
	# ubuntu-noble default).  This comes ahead of the feature loop, so an
	# env's own ops/<feature>.yml files can still override the stemcell.
	if ( $self->want_feature('use-jammy') ) {
		bail(
			"Cannot use both the #c{use-jammy} and #c{resolute} features: each " .
			"one pins the director to a different stemcell."
		) if $self->want_feature('resolute');

		if ( $self->is_create_env ) {
			# The proto-BOSH's own VM.  PVE takes its stemcell from the
			# stemcell_url and stemcell_sha1 params, so there is nothing to
			# add there; every other IaaS has an upstream stemcell ops file.
			my $cpi = ( $iaas eq 'google' ) ? 'gcp' : $iaas;
			$self->add_files("bosh-deployment/${cpi}/use-jammy.yml")
				if $self->kit_has_file("bosh-deployment/${cpi}/use-jammy.yml");
		} else {
			# A director-deployed BOSH names its stemcell os in /stemcells,
			# which overlay/no-proto.yml defaults to ubuntu-noble.
			$self->add_files("overlay/use-jammy-non-proto.yml");
		}
	}

	my $trust_both = 0;
	for my $feature ( $self->features ) {
		if ( $feature eq 'iam-instance-profile' ) {
			bail("Cannot use IAM instance profiles if not deploying to AWS") if $iaas ne 'aws';
			$self->add_files("overlay/addons/iam-profile.yml");

		} elsif ( $feature eq 's3-blobstore' ) {
			$self->add_files(qw(
				bosh-deployment/aws/s3-blobstore.yml
				overlay/addons/s3-blobstore.yml
			));
			if ( $self->want_feature("s3-blobstore-iam-instance-profile") ) {
				bail("Cannot use IAM instance profiles if not deploying to AWS") if $iaas ne 'aws';
				$self->add_files("overlay/addons/s3-blobstore-iam-profile.yml");
			}

		} elsif ( $feature eq 'bbr' ) {
			# The vendored ops file adds the backup-and-restore-sdk release
			# and colocates its database-backup-restorer job, which the
			# bbr-uaadb and bbr-credhubdb jobs in the base manifest call
			# into.  overlay/addons/bbr.yml adds the SSH account bbr logs
			# in as.
			#
			# That account is appended to the user_add job that
			# bosh-deployment/jumpbox-user.yml installs and
			# overlay/addons/op-users.yml rewrites.  Under skip-op-users
			# neither file is loaded, so nothing has pulled in the os-conf
			# release the job comes from and we have to add it ourselves.
			$self->add_files('bosh-deployment/bbr.yml');
			$self->add_files('overlay/releases/os-conf.yml')
				if $self->want_feature('skip-op-users');
			$self->add_files('overlay/addons/bbr.yml');

		} elsif ( $feature eq 'minio-blobstore' ) {
			bail(
				"Can only specify one of: s3-blobstore, minio-blobstore"
			) if $self->want_feature('s3-blobstore');
			$self->add_files("overlay/addons/minio-blobstore.yml");

		} elsif ( $feature eq '+internal-blobstore' ) {
			$self->add_files("overlay/addons/internal-blobstore.yml");

		} elsif ( $feature =~ /^(external-db-mysql|external-db-postgres)$/ ) {
			$self->add_files(qw(
				overlay/addons/external-db-internal-db-cleanup.yml
				overlay/addons/external-db.yml
			));
			if ( $feature eq "external-db-mysql" ) {
				$self->add_files('overlay/addons/external-db-mysql.yml');
			}
			$self->add_files(
				$self->want_feature("external-db-no-tls")
				? "overlay/addons/external-db-no-tls.yml"
				: "overlay/addons/external-db-ca.yml"
			);

		} elsif ( $feature eq 'trust-parent-bosh' ) {
			# The ocfp feature folds this one in (ocfp/trust-parent-bosh.yml),
			# so only a classic env reaches this branch.  The parent CA comes
			# from genesis.bosh_exodus_base, which Genesis only sets for a
			# director that another director deploys.
			if ( $self->is_create_env ) {
				$abort = 1;
				error(
					"The #c{trust-parent-bosh} feature trusts the CA of the director " .
					"that deploys this one, and a create-env BOSH has no parent " .
					"director.  Remove #c{trust-parent-bosh} from the features list."
				);
				next;
			}
			$self->add_files('overlay/addons/trust-parent-bosh.yml');

		} elsif ( $feature eq 'trust-bosh' ) {
			# The ocfp feature folds this one in (ocfp/trust-bosh.yml), so only a
			# classic env reaches this branch.  Both overlays write the one
			# bundle, so when trust-parent-bosh is on too, the combined overlay
			# below replaces their two values with a single well formed one.
			$self->add_files('overlay/addons/trust-bosh.yml');
			$trust_both = 1 if $self->want_feature('trust-parent-bosh');

		} elsif ( $feature eq 'trust-blacksmith-ca' ) {
			$self->add_files('overlay/addons/trust-blacksmith-ca.yml')
				unless $self->want_feature("ocfp");

		} elsif ( $feature eq 'ocfp' ) {
			my $env = $self->env;
			my $env_type = $env->ocfp_type;
			my $ocfp_iaas = $iaas eq 'google' ? 'gcp' : $iaas;
			# Default OCFP features
			$self->add_files(
				"ocfp/meta.yml",
				"ocfp/ocfp.yml",
				"ocfp/${ocfp_iaas}/base.yml",
				"ocfp/${ocfp_iaas}/${env_type}.yml",
				"overlay/addons/doomsday-integration.yml",
				"overlay/addons/bloc-worker-integration.yml"
			);
			$self->remove_files( "overlay/cpis/${ocfp_iaas}.yml", "overlay/cpis/${ocfp_iaas}-proto.yml", );

			# First handle the iaas-specific files
			if ( $iaas eq 'aws' ) {
				$self->add_files(
					"ocfp/meta-blobstore.yml",
					"ocfp/remove-internal-blobstore.yml",
					"bosh-deployment/aws/s3-blobstore.yml",
				) unless $self->want_feature("+internal-blobstore");

			} elsif ( $iaas eq 'google' ) {
				$self->add_files(
					"ocfp/gcp/blobstore.yml",
					"bosh-deployment/gcp/gcs-blobstore.yml",
				) unless $self->want_feature("+internal-blobstore");

			} elsif ( $iaas eq 'openstack' ) {    # Using internal blobstore initially
				$self->add_files(
					"ocfp/remove-internal-blobstore.yml",
					"ocfp/openstack/compatible-blobstore.yml",
				) unless $self->want_feature("+internal-blobstore");

			} elsif ( $iaas eq 'stackit' ) {      # Using internal blobstore initially
				$self->add_files(
					"ocfp/remove-internal-blobstore.yml",
					"ocfp/stackit/compatible-blobstore.yml",
				) unless $self->want_feature("+internal-blobstore");

			} elsif ( $iaas eq 'pve' ) {          # Internal by default; opt-in external (RustFS)
				# PVE has no cloud-native blobstore; the kit defaults to the
				# director's internal blobstore. Operators with an external
				# S3-compatible endpoint (RustFS, MinIO, etc) provisioned
				# alongside the bloc opt in by adding pve-external-blobstore
				# to features. ocfp/remove-internal-blobstore.yml drops the
				# internal blobstore job; pve/compatible-blobstore.yml wires
				# the S3 client config from secret/config/<bloc>/<env>/bosh/
				# blobstores/bosh (populated by `ocfp bootstrap artifacts`).
				if ( $self->want_feature('pve-external-blobstore') ) {
					$self->add_files(
						"ocfp/remove-internal-blobstore.yml",
						"ocfp/pve/compatible-blobstore.yml",
					);
				}

				# Auth mode: API token by default (ocfp/pve/base.yml). Opt in to
				# username/password auth with the pve-userpass-auth feature, which
				# sources password from vault and clears api_token so only the
				# active credential is referenced (no empty placeholder to entomb).
				$self->add_files_if_wants('pve-userpass-auth', 'ocfp/pve/auth-userpass.yml');

				# DLB/HA registration: opt-in via pve-ha-dlb. Registers every
				# CPI-created VM (director + cloud_provider) as a PVE HA
				# resource with auto-rebalance and hard-fails create_vm if the
				# config-drive ISO pool is not shared storage. Requires PVE
				# 9.2+ with cluster crs=ha=dynamic, and bosh-proxmox-cpi
				# 0.10.0+ for the pve.ha block (hooks/check.pm enforces the
				# pin). Must load after the IaaS baseline
				# overlay/cpis/pve-base.yml, which is guaranteed by blueprint.pm
				# processing the IaaS block before this feature loop.
				# The cloud_provider ops are proto-only (director-deployed envs
				# have no /cloud_provider key), so they live in a separate file
				# gated on create-env.
				$self->add_files_if_wants('pve-ha-dlb', 'overlay/cpis/pve-ha.yml');
				$self->add_files_if_wants('pve-ha-dlb', 'overlay/cpis/pve-ha-proto.yml')
					if $self->is_create_env;

				# Multi-storage placement: opt-in via pve-storage-sets. It
				# declares named groups of shared NFS storages and binds the
				# root, ephemeral, and persistent disk roles to them, so the
				# director spreads workload disks across a group instead of
				# pinning each class to one pool. Requires CPI 0.6.0 or newer.
				# Like pve-ha-dlb these files must load after the IaaS baseline
				# overlay/cpis/pve-base.yml, which blueprint.pm guarantees by
				# processing the IaaS block before this feature loop.
				#
				# There is no proto counterpart on purpose. The CPI refuses a
				# set-managed placement until it can lock the allocation
				# journal, and create-env runs the CPI where /var/vcap/store
				# does not exist, so the cloud_provider block keeps the scalar
				# placement it has always had.
				if ( $self->want_feature('pve-storage-sets') ) {
					$self->add_files(
						'ocfp/pve/storage-sets.yml',
						'overlay/cpis/pve-storage-sets.yml',
					);
				}

			} else {
				$self->kit_bug(
					"The ocfp feature has not been implemented for the $iaas " . "infrastructure" );
			}

			# Automatically include trusted cas if they exist
			$self->add_files_if_secret_exists(
				($env->secrets_mount . '/certs/org:ca') => 'ocfp/trust-org-ca.yml'
			);
			$self->add_files_if_secret_exists(
				($env->secrets_base . 'ssl/ca') => 'ocfp/trust-bosh.yml'
			);

			if ($env_type ne 'mgmt') {
				$self->add_files(
					'ocfp/trust-parent-bosh.yml',
					'overlay/addons/blacksmith-integration.yml'
				);
				$self->add_files_if_secret_exists(
					$env->exodus_mount . $env->name . '/blacksmith:blacksmith_ca' =>
					'ocfp/trust-blacksmith-ca.yml'
				);
			}

			$self->add_files_if_wants("+ocfp-ext-db",
				"overlay/addons/external-db-internal-db-cleanup.yml",
				"ocfp/meta-external-db.yml",
				"ocfp/external-db.yml"
			);

			$self->add_files_if_wants("external-db-no-tls",
				"overlay/addons/external-db-no-tls.yml"
			);

			$self->add_files_if_wants('bosh-lb', 'ocfp/bosh-lb.yml');

			# End of OCFP mega-feature cluster

		} elsif ( $feature eq 'openbao' ) {
			$self->add_files(
				"overlay/addons/openbao.yml",
				"overlay/releases/openbao.yml",
			);

			# The seal mode comes from params.openbao_seal (see the features
			# hook).  The features hook adds +openbao-static-seal for static
			# mode, which also scopes the seal key credential in kit.yml, so
			# the overlay choice follows that feature to keep the two in step.
			my $seal = openbao_seal_helpers($self)->openbao_seal_state($self->env);
			unless ($seal->{valid}) {
				$abort = 1;
				error(
					"#c{params.openbao_seal} must be #c{static} or #c{shamir}, not #C{%s}.",
					$seal->{param} // ''
				);
			}
			if ( $self->want_feature('+openbao-static-seal') ) {
				$self->add_files("overlay/addons/openbao-static-seal.yml");

				# The rotation addon stores the outgoing key and its id here
				# until the operator finishes the rotation.  OpenBao needs the
				# previous key to read data still wrapped with it.
				$self->add_files_if_secret_exists(
					$self->env->secrets_base . 'openbao/seal/static-previous' =>
					'overlay/addons/openbao-static-seal-previous.yml'
				);
			} else {
				$self->add_files("overlay/addons/openbao-shamir-seal.yml");
			}

		} elsif ( $feature eq 'bosh-lb' && $self->want_feature('ocfp') ) {
			# The ocfp branch above has already added ocfp/bosh-lb.yml.

		} elsif ( $feature eq 'bosh-lb' ) {
			# The VM extension is defined in the cloud config of the director
			# that deploys this one.  A create-env director has no cloud
			# config, so the extension would be silently ignored there.
			if ( $self->is_create_env ) {
				$abort = 1;
				error(
					"The #c{bosh-lb} feature attaches a VM extension from the cloud " .
					"config of the director that deploys this one, and a create-env " .
					"BOSH has no cloud config.  Remove #c{bosh-lb}, or deploy this " .
					"director from another BOSH director."
				);
				next;
			}
			$self->add_files('overlay/addons/bosh-lb.yml');

		} elsif ( basic_feature($feature) ) {
			$self->add_files("overlay/addons/${feature}.yml");
			$self->add_files_if_exists("overlay/releases/${feature}.yml");

		} elsif ( noop_feature($feature) ) {
			# Do nothing
			#

		} elsif ( $feature =~ /^bosh-deployment\/.*/ ) {
			next if in_array($feature, $self->{files});
			$self->add_files("${feature}.yml");

		} elsif ( -f $self->env->path("ops/${feature}.yml") ) {
			$self->add_files( $self->env->path("ops/${feature}.yml") );

		} elsif ( $feature eq ( $iaas // '' ) ) {
			# Non-OCFP envs may name their IaaS as a feature; its CPI files were
			# already added when the IaaS baseline was processed above.  This
			# sits after the ops/<feature>.yml fallback, so an env that ships
			# its own ops/<iaas>.yml keeps getting it.

		} else {
			$abort = 1;
			error( "The #c{%s} feature is invalid. See the manual for list of valid " . "features.",
				$feature );
		}
	}

	bail(
		"#R{Cannot continue} - fix your #C{%s} file to resolve these issues.",
		$self->relative_env_path,
	) if $abort;

	# trust-bosh and trust-parent-bosh both set the bundle the director hands
	# its VMs, so one overlay builds it from all three sources.  It has to
	# load after the two single overlays.
	$self->add_files('overlay/addons/trust-bosh-and-parent.yml') if $trust_both;

	# Ubuntu resolute stemcells (opt-in; the default stays ubuntu-noble).
	#
	# This has to come after the feature loop, because bbr adds its own
	# noble-compiled release there and the resolute pins must win over it.
	if ( $self->want_feature('resolute') ) {
		bail(
			"Cannot use both the #c{resolute} and #c{source-releases} features: " .
			"resolute swaps in releases compiled for the resolute stemcell, " .
			"while source-releases compiles them on the director."
		) if $self->want_feature('source-releases');
		bail(
			"The #c{resolute} feature does not support the warden CPI, because " .
			"bosh-lite's garden-runc and bosh-warden-cpi releases are pinned for " .
			"a specific stemcell."
		) if $iaas eq 'warden';

		# One upstream ops file re-pins every compiled release the kit loads
		# (bosh, bpm, uaa, credhub, backup-and-restore-sdk, garden-runc) to
		# the resolute builds.  The releases the kit adds elsewhere (os-conf,
		# bosh-dns, syslog, node-exporter, openbao, toolbelt, and the CPIs)
		# come from bosh.io or GitHub as uncompiled tarballs, so the
		# director compiles them for whatever stemcell it runs.
		$self->add_files('bosh-deployment/misc/use-compiled-resolute-releases.yml');

		# That ops file creates garden-runc and backup-and-restore-sdk when
		# the manifest lacks them, so prune whichever the director does not use.
		$self->add_files('overlay/addons/resolute-no-garden.yml');
		$self->add_files('overlay/addons/resolute-no-bbr-sdk.yml')
			unless $self->want_feature('bbr');

		if ( $self->is_create_env ) {
			# The proto-BOSH's own VM.  PVE takes its stemcell from the
			# stemcell_url and stemcell_sha1 params, so there is nothing to
			# add there; every other IaaS has an upstream stemcell ops file.
			my $cpi = ( $iaas eq 'google' ) ? 'gcp' : $iaas;
			$self->add_files("bosh-deployment/${cpi}/use-resolute.yml")
				if $self->kit_has_file("bosh-deployment/${cpi}/use-resolute.yml");
		} else {
			# A director-deployed BOSH names its stemcell os in /stemcells,
			# which overlay/no-proto.yml defaults to ubuntu-noble.
			$self->add_files('overlay/addons/resolute.yml');
		}
	}

	# Cleanup
	if ( $self->is_create_env ) {

		# If this is a `create-env` BOSH and one of the iam-instance-profile or
		# s3-blobstore-iam-instance-profile features are requested, then we need
		# to ensure the proto-BOSH has the correct cloud properties
		$self->add_files(
			"bosh-deployment/aws/cli-iam-instance-profile.yml",
			"overlay/addons/proto-iam-profile.yml"
		) if $self->want_feature("iam-instance-profile") || $self->want_feature("s3-blobstore-iam-instance-profile");
	}

	# Use params.availability_zones if set, otherwise default to "z1"
	$self->add_files("overlay/set-availability-zone.yml");

	# Upgrade check
	my $prev_version = $self->env->exodus_lookup( "kit_version", "" );
	bail(
		"Detected previous deployment of BOSH kit v%s- please upgrade to at " .
		"least bosh kit 2.3.0 before upgrading to > 3.0.0"
	) if $prev_version ne "" && !new_enough( $prev_version, "2.2.7-rc.0" );

	return $self->done;
}

# }}}

# Support methods {{{
my $_basic_features = {map { ( $_, 1 ) } qw(
	vault-credhub-proxy node-exporter bosh-metrics okta blacksmith-integration
	doomsday-integration bloc-worker-integration openbao
)};
sub basic_feature { return $_basic_features->{ $_[0] }; }

my $_noop_features = {map { ( $_, 1 ) } qw(
	+proto source-releases resolute use-jammy s3-blobstore-iam-instance-profile
	external-db-no-tls
	skip-op-users bosh-dns-healthcheck netop-access sysop-access toolbelt
	+aws-secret-access-keys +s3-blobstore-secret-access-keys +external-db
	+ocfp-ext-db +internal-database +blacksmith-credentials +doomsday-credentials
	+bloc-worker-credentials
	pve-external-blobstore pve-userpass-auth pve-ha-dlb pve-storage-sets
	+aws +azure +google +vsphere +openstack +pve +stackit +warden
	+openbao-static-seal
)};
sub noop_feature { return $_noop_features->{ $_[0] } }

# openbao_seal_helpers - the package holding the OpenBao seal helpers {{{
sub openbao_seal_helpers {
	my ($self) = @_;
	my $pkg = 'Genesis::Hook::Features::BOSH';
	require( $self->env->kit->path('hooks/features.pm') )
		unless $pkg->can('openbao_seal_state');
	return $pkg;
}
# }}}

sub is_create_env {
	return $_[0]->env->use_create_env;
}

sub add_files_if_secret_exists {
	my ( $self, $path_to_check, @files ) = @_;
	$self->add_files(@files) if $self->env->vault->has($path_to_check);
}

# }}}

1;

# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
