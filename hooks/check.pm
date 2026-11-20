package Genesis::Hook::Check::BOSH v4.3.0;

use v5.20; # Genesis supports min perl v5.20.
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

# Parent class inheritance
use parent qw(Genesis::Hook::Check);

# Import required functions
use Genesis qw/bail info warning error in_array new_enough/;

# init - Initialize the hook and check minimum Genesis version {{{
sub init {
	my ($class, %ops) = @_;
	my $obj = $class->SUPER::init(%ops);
	$obj->check_minimum_genesis_version('3.1.0-rc.24');
	return $obj;
}

# }}}

# perform - Main hook execution {{{
sub perform {
	my ($self) = @_;
	my $ok = 1;

	# Version compatibility checks
	$ok = 0 unless $self->check_version_compatibility();

	# Cloud Config checks
	$ok = 0 unless $self->check_cloud_config();

	# Environment Parameter checks
	$ok = 0 unless $self->check_environment_parameters();

	# OpenBao seal mode and seal key checks
	$ok = 0 unless $self->check_openbao_seal();

	return $self->done($ok);
}

# }}}

# check_cloud_config - Validate cloud config requirements {{{
sub check_cloud_config {
	my ($self) = @_;

	$self->start_check('cloud-config');

	return $self->check_result('cloud-config', 'skipped', "not applicable to create env environments") if $self->use_create_env;
	return $self->check_result('cloud-config', 'skipped', "OCFP env manages its own cloud-config") if $self->is_ocfp;
	return $self->check_result('cloud-config', 'failed', "no cloud config found") unless $self->env->has_config('cloud');

	my ($vm_type, $network, $disk_type);
	my $env = $self->env;

	# Legacy was hard coded
	$vm_type = "large";
	$network = "bosh";
	$disk_type = "bosh";

	$self->has_entry('cloud-config','vm_type', $vm_type);
	$self->has_entry('cloud-config','network', $network);
	$self->has_entry('cloud-config','disk_type', $disk_type);
	return $self->check_result('cloud-config');
}

# }}}

# check_environment_parameters - Validate environment-specific parameters {{{
sub check_environment_parameters {
	my ($self) = @_;

	# Check trust-parent-bosh feature requirements
	if ($self->env->has_feature('trust-parent-bosh') && !$self->env->has_feature('ocfp')) {
		$self->start_check('trust-parent-bosh');
		return $self->check_result(
			'trust-parent-bosh',
			'failed',
			"The trust-parent-bosh feature needs a director that another BOSH " .
			"deploys; a create-env BOSH has no parent director"
		) if $self->use_create_env;
		my $parent_env = $self->env->lookup('genesis.bosh_env');
		unless ($parent_env) {
			return $self->check_result(
				'trust-parent-bosh',
				'failed',
				"The trust-parent-bosh feature requires 'genesis.bosh_env' to be set"
			);
		}

		# Read the CA from the same exodus record the manifest reads it from
		# (genesis.bosh_exodus_base), which is the deploying director's.
		my $parent_ca = eval { $self->env->director_exodus_lookup('ca_cert') };
		unless ($parent_ca) {
			return $self->check_result(
				'trust-parent-bosh',
				'warning',
				"Cannot find the ca_cert of the $parent_env BOSH director in its exodus data"
			);
		}
		$self->check_result('trust-parent-bosh');
	}

	if ($self->iaas eq 'vsphere') {
		$self->start_check('environment');
		for my $ds_type (qw(ephemeral persistent)) {
			my $param_name = "vsphere_${ds_type}_datastores";
			$self->has_entry('environment', 'params', $param_name, type => 'array', msg => 'is an array');
		}
		return $self->check_result('environment');
	} elsif ($self->iaas eq 'aws') {
		$self->start_check('environment');

		# Check for outdated parameters.
		#
		# Only fires in OCFP mode (both hosted and create-env variants).
		# In non-OCFP create-env, these param names are actively load-
		# bearing via overlay/cpis/aws-proto.yml; in non-OCFP hosted,
		# there's no manifest-level `bosh-configs.cpi.*` target so the
		# migration message is misleading.  A longer-term unified-schema
		# design is tracked separately and will supersede this check.
		my $moved_params = $self->is_ocfp ? {
			ephemeral_disk_size => 'bosh-configs.cpi.ephemeral_disk_size_in_mb',
			persistent_disk_size => 'bosh-configs.cpi.persistent_disk_size_in_mb',
			aws_disk_type => 'bosh-configs.cpi.default_disk_type',
			aws_instance_type => 'bosh-configs.cpi.instance_type',
			aws_security_groups => 'params.security_groups',
		} : {};

		# Check for moved parameters
		my @found_moved_params = grep {
			$self->env->lookup("params.$_")
		} keys %$moved_params;

		if (@found_moved_params) {
			$self->start_check('environment');
			return $self->check_result(
				'environment',
				'failed',
				"the following parameters have moved:\n".
				join("\n", map { sprintf(
					"[[ - #R{params.%s}  => >>(now: #g{%s})",
					$_, $moved_params->{$_}
				)} @found_moved_params).
				"\nPlease update your environment configuration accordingly."
			);
		}	
		return $self->check_result('environment');
	} elsif ($self->iaas eq 'pve') {
		$self->start_check('environment');

		# The bosh-proxmox-cpi release entry used to be assembled from a local
		# dev tarball path (file://((pve_cpi_release_path))); it now takes a
		# complete URL and defaults to the published release. A leftover
		# pve_cpi_release_path no longer feeds any merge, so the env would
		# quietly deploy the default release instead of the named tarball.
		if ($self->env->lookup("params.pve_cpi_release_path")) {
			return $self->check_result(
				'environment',
				'failed',
				"the following parameters have moved:\n".
				"[[ - #R{params.pve_cpi_release_path}  => >>(now: #g{params.pve_cpi_release_url})\n".
				"The release entry now takes a complete URL: use a file:// URL for a ".
				"locally built tarball, or drop the parameter to deploy the kit's ".
				"default published bosh-proxmox-cpi release."
			);
		}

		# The cpi configs this kit writes rely on bosh-proxmox-cpi applying
		# the credential keys as a group, which it does from 0.9.4 (CPI commit
		# 6953b44b).  An older CPI lets each credential key the config omits
		# inherit the job's own value, so a child's config held by its parent
		# can silently create VMs with the parent's token.  This sees only the
		# env's own pin, so parents still have to be upgraded first.
		my (@failures, @warnings);
		my $cpi_version = $self->env->lookup('params.pve_cpi_release_version');
		if (defined($cpi_version) && $cpi_version ne '') {
			if ($cpi_version =~ /\+/) {
				# A build-metadata version such as 0+dev.1 names a local build, and
				# its number says nothing about which CPI commits it contains.
				push @warnings,
					"params.pve_cpi_release_version is #y{$cpi_version}, a development ".
					"build the kit can't compare.  Confirm that the build includes ".
					"bosh-proxmox-cpi commit 6953b44b, which first shipped in 0.9.4.";
			} elsif (!new_enough($cpi_version, '0.9.4')) {
				push @failures,
					"params.pve_cpi_release_version is #R{$cpi_version}, but this kit ".
					"needs bosh-proxmox-cpi 0.9.4 or later.  Older CPIs let a cpi ".
					"config that omits a PVE credential inherit the director's own, ".
					"so raise the pin, or drop it to deploy the kit's default release.";
			}
		}

		# The pve-ha-dlb feature sets the pve.ha block, which bosh-proxmox-cpi
		# reads from 0.10.0.  An older CPI's job spec declares no pve.ha
		# properties, so BOSH drops them at render and the director registers
		# nothing for HA or the DLB, with no error to show for it.  An env
		# without a pin deploys the kit's default release.  A +dev build gets
		# the warning above instead, since its number can't be compared.  The
		# feature loads its files only on the ocfp path, so elsewhere it is a
		# no-op and needs no particular CPI.
		if ($self->is_ocfp && $self->env->has_feature('pve-ha-dlb')) {
			my $pinned = defined($cpi_version) && $cpi_version ne '';
			my $effective = $pinned ? $cpi_version : $self->default_pve_cpi_release_version;
			if (defined($effective) && $effective !~ /\+/ && !new_enough($effective, '0.10.0')) {
				push @failures,
					"the #C{pve-ha-dlb} feature needs bosh-proxmox-cpi 0.10.0 or later, but ".
					"this env deploys #R{$effective}".($pinned ? "" : ", the kit's default release").".  ".
					"Older CPIs don't know the pve.ha properties the feature sets, so the ".
					"director would register no VM for HA or the DLB.  Set ".
					"params.pve_cpi_release_version, params.pve_cpi_release_sha1, and ".
					"params.pve_cpi_release_url together to a newer release, or drop the feature.";
			}
		}

		my @inline = $self->inline_pve_credential_problems;
		push @failures,
			"bosh-configs.director-cpi.cpis is uploaded as it resolves, without ".
			"the cpi-config hook, so a PVE credential there must be a single ".
			"#C{(( vault \"...\" ))} call or an absolute #C{((/path))} CredHub ".
			"reference.  These can't be checked or would be stored in plaintext:\n".
			join("\n", map { "[[  - >>$_" } @inline)
			if @inline;

		return $self->check_result('environment', 'failed', join("\n\n", @failures))
			if @failures;
		return $self->check_result('environment', 'warning', join("\n\n", @warnings))
			if @warnings;
		return $self->check_result('environment');
	}
	return 1;
}

# }}}
# default_pve_cpi_release_version - the CPI version an env without a pin deploys {{{
#
# This is the bosh-proxmox-cpi version the kit deploys when an env sets no
# pin.  It reads overlay/cpis/pve.yml, which ocfp/pve/base.yml must match,
# so the check can't drift from the default the merge uses.  It returns
# undef when the file can't be read.
sub default_pve_cpi_release_version {
	my ($self) = @_;
	my $file = $self->env->kit->path('overlay/cpis/pve.yml');
	open(my $fh, '<', $file) or return undef;
	local $/;
	my $yaml = <$fh>;
	close($fh);
	return $1 if $yaml =~ /^\s*pve_cpi_release_version:\s*["']?([^"'\s]+)/m;
	return undef;
}

# }}}
# inline_pve_credential_problems - PVE credentials in inline director-cpi entries that would not stay secret {{{
#
# Genesis uploads bosh-configs.director-cpi.cpis to the director as it
# resolves, and the cpi-config hook never sees it.  A (( vault )) value is
# entombed into the director's own CredHub on the way, and an absolute
# ((/...)) reference passes through, but a literal or any other expression,
# such as (( grab params.pve_api_token )), resolves to the credential itself.
#
# So this reads the unevaluated env, where the expressions are still visible,
# and applies the cpi-config hook's path-aware rule to every entry of type
# pve.  A credential key must be left out, or hold exactly one (( vault "..." ))
# call whose arguments are all quoted strings, or an absolute reference.  A
# null is refused, because the CPI fails on a credential key that is present
# without a value.  Every entry's type must be a literal, because an
# expression could hide a PVE entry, and a cpis list, entry, properties, or
# pve block given as an expression fails too, because the credentials inside
# it can't be seen.
#
# The post-deploy hook scans the resolved payload before it is uploaded, so
# this is the early warning and that is the authoritative check.
#
# Returns one description for each problem found.
my $VAULT_CALL = qr/^\(\(\s*vault(?:\s+"(?:[^"\\]|\\.)*")+\s*\)\)$/;
my $ABSOLUTE_REFERENCE = qr/^\(\(\/[^()\s]+\)\)$/;
my $EXPRESSION = qr/\(\(.*\)\)/s;


sub inline_pve_credential_problems {
	my ($self) = @_;
	my $cpis = $self->env->lookup_unevaled('bosh-configs.director-cpi.cpis');
	return () unless defined($cpis);
	return (
		"#C{bosh-configs.director-cpi.cpis} is not written out as a list, so ".
		"the credentials in it can't be seen."
	) unless ref($cpis) eq 'ARRAY';

	my $rule = $self->pve_credential_rule;
	my @problems;
	for my $i (0 .. $#$cpis) {
		my $entry = $cpis->[$i];
		my $name = (ref($entry) eq 'HASH' && defined($entry->{name}) && !ref($entry->{name}))
			? " ($entry->{name})" : '';
		my $where = "#C{bosh-configs.director-cpi.cpis[$i]}$name";
		if (ref($entry) ne 'HASH') {
			push @problems, "$where is not written out as a map, so its type and credentials can't be seen.";
			next;
		}
		my $type = $entry->{type};
		if (!defined($type) || ref($type) || $type =~ $EXPRESSION) {
			push @problems, "$where #R{type} must be a literal string, because an expression could hide a PVE entry.";
			next;
		}
		next unless $type eq 'pve';

		my $properties = $entry->{properties};
		next unless defined($properties);
		if (ref($properties) ne 'HASH') {
			push @problems, "$where #R{properties} is not written out as a map, so its credentials can't be seen.";
			next;
		}
		if (defined($properties->{pve}) && ref($properties->{pve}) ne 'HASH') {
			push @problems, "$where #R{properties.pve} is not written out as a map, so its credentials can't be seen.";
			next;
		}
		for my $node ($rule->can('pve_credential_nodes')->($properties)) {
			my ($path, $value, $kind) = @$node;
			next unless $kind eq 'credential';
			if (!defined($value)) {
				push @problems, "$where #R{properties.$path} is null, which the CPI refuses, so leave the key out instead.";
				next;
			}
			next if !ref($value) && ($value =~ $VAULT_CALL || $value =~ $ABSOLUTE_REFERENCE);
			push @problems, "$where #R{properties.$path} must be a single (( vault \"...\" )) call or an absolute ((/...)) reference.";
		}
	}
	return @problems;
}

# }}}
# pve_credential_rule - the package holding the PVE credential rule {{{
#
# The rule lives in the cpi-config hook, which applies it to every config it
# writes, so the inline check can't drift from it.
sub pve_credential_rule {
	my ($self) = @_;
	my $pkg = 'Genesis::Hook::CpiConfig::BOSH';
	require( $self->env->kit->path('hooks/cpi-config.pm') )
		unless $pkg->can('pve_credential_nodes');
	return $pkg;
}

# }}}

# check_openbao_seal - Validate the OpenBao seal mode and seal keys {{{
#
# Only envs with the openbao feature are checked; every other env passes
# without a vault read.  An env that cannot be proven new must choose its
# seal mode explicitly, because the default for new envs (static) would
# start a seal migration on an initialized Shamir cluster.
#
# In static mode the check also guards the key itself.  Depending on the
# Genesis version and on --fix-secrets or fix_on_deploy, missing secrets are
# generated either before this check or after it.  A missing key therefore
# fails the check outright, and a key that was already regenerated before
# the check is caught by two records:
#   - exodus openbao_static_key_id, the id of the key a running static
#     server last unsealed with (written by the post-deploy hook); the
#     current key, or during a rotation the previous key, must derive to it;
#   - openbao/seal/escrow, written by the openbao-rotate-seal-key escrow
#     action after a verified copy; a deploy with no recorded key id (a
#     migration from Shamir, or a brand new server) needs one that matches
#     the current key, so the key exists outside the provider first.  The
#     record may name the deploying vault itself when that vault is not
#     this env's OpenBao (a new director deploying from an inception vault),
#     but never this env's OpenBao.
# Seal key values are validated but never printed; key ids are not secret.
sub check_openbao_seal {
	my ($self) = @_;
	return 1 unless $self->want_feature('openbao');

	my $name = 'openbao seal';
	my $env = $self->env;
	my $helpers = $self->openbao_seal_helpers;
	my $state = $helpers->openbao_seal_state($env);
	$self->start_check($name);

	return $self->check_result($name, 'failed', sprintf(
		"#c{params.openbao_seal} must be #c{static} or #c{shamir}, not #C{%s}",
		ref($state->{param}) ? 'a '.lc(ref($state->{param})) : $state->{param} // ''
	)) unless $state->{valid};

	if (!defined($state->{param}) && ($state->{source} // '') eq 'existing-default') {
		return $self->check_result($name, 'failed', sprintf(
			"#c{params.openbao_seal} is not set, and %s, so the environment must ".
			"choose a seal mode explicitly.  Add #c{openbao_seal: shamir} under ".
			"#c{params} to keep a Shamir seal, or add #c{openbao_seal: static} ".
			"only after reading the static seal migration runbook in ".
			"#C{docs/openbao-operations.md}, because on an initialized Shamir ".
			"server that starts a seal migration.",
			$state->{reason} // 'the kit could not prove that it is new'
		));
	}

	# The exodus data records the mode this kit last rendered, so an env
	# deployed on the default keeps it; ask for the param, but go ahead.
	my $implicit = '';
	if (!defined($state->{param}) && ($state->{source} // '') =~ /^(exodus|new-default)$/) {
		$self->check_result($name, 'warning', sprintf(
			"#c{params.openbao_seal} is not set; using the #c{%s} seal %s.  Add ".
			"#c{openbao_seal: %s} under #c{params} to make it explicit, which also ".
			"stops the kit from reading the vault to decide on every command.",
			$state->{mode},
			$state->{source} eq 'exodus'
				? 'this environment was last deployed with'
				: 'that new environments default to',
			$state->{mode}
		));
		$self->start_check($name);
		$implicit = $state->{source} eq 'exodus'
			? ' (kept from the last deploy)' : ' (new environment default)';
	}

	my $disabled = $env->lookup('params.openbao_seal_static_disabled', undef);
	if ($state->{mode} eq 'shamir') {
		return $self->check_result($name, 'failed',
			"#c{params.openbao_seal_static_disabled} applies only to the static ".
			"seal; remove it, or set #c{openbao_seal: static} while migrating ".
			"back to Shamir"
		) if $disabled && $disabled ne 'false';
		return $self->check_result($name, 'passed', "shamir seal$implicit");
	}
	my $mode_label = "static seal$implicit";

	my $exodus   = $helpers->openbao_exodus($env);
	my $recorded = ref($exodus) eq 'HASH' ? $exodus->{openbao_static_key_id} : undef;
	$recorded = undef unless defined($recorded) && !ref($recorded) && $recorded ne '';

	# Static mode: the current key must be stored exactly as 64 lowercase
	# hex characters.  OpenBao does not trim the key file, so a stored value
	# with a trailing newline stops the server from starting.
	my $current = $helpers->openbao_vault_secret($env, 'openbao/seal/static');
	unless ($current && defined($current->{key})) {
		return $self->check_result($name, 'failed', sprintf(
			"the static seal key #C{openbao/seal/static:key} is not in the vault, but ".
			"the server last unsealed with key id #C{%s}.  Restore that key from the ".
			"escrow vault before deploying; a new key cannot unseal the existing data.",
			$recorded
		)) if $recorded;
		# Fail rather than warn: a deploy that fixes secrets after this check
		# would otherwise render a fresh key that was never escrowed.
		return $self->check_result($name, 'failed',
			"$mode_label; the seal key #C{openbao/seal/static:key} is not in the vault ".
			"yet.  Run #c{genesis add-secrets}, then escrow the key with ".
			"#c{genesis <env> do openbao-rotate-seal-key escrow --escrow-target <vault>} ".
			"before deploying."
		);
	}
	if (my $problem = $helpers->openbao_static_key_problem($current->{key})) {
		return $self->check_result($name, 'failed',
			"the static seal key #C{openbao/seal/static:key} is unusable because $problem"
		);
	}
	my $current_id = $helpers->openbao_static_key_id($current->{key});

	# A rotation in progress keeps the outgoing key and its id beside the
	# current key.  The release needs both, and the id must be the one the
	# server derived for that key when it was current.
	my $previous = $helpers->openbao_vault_secret($env, 'openbao/seal/static-previous');
	my $rotating = 0;
	if ($previous) {
		if (my $problem = $helpers->openbao_static_key_problem($previous->{key})) {
			return $self->check_result($name, 'failed',
				"the previous static seal key #C{openbao/seal/static-previous:key} is unusable because $problem"
			);
		}
		my $want = $helpers->openbao_static_key_id($previous->{key});
		return $self->check_result($name, 'failed',
			"#C{openbao/seal/static-previous:id} does not match the id derived from ".
			"the previous key; OpenBao could not find the data that key wrapped.  ".
			"Store the derived id with #c{genesis <env> do openbao-rotate-seal-key repair-id}"
		) unless defined($previous->{id}) && $previous->{id} eq $want;
		$rotating = $previous->{key} ne $current->{key};
	}

	if ($recorded) {
		# The server is already static: the key we are about to render must be
		# the one it runs on, or the outgoing key of a rotation must be.
		my $matches = $recorded eq $current_id
			|| ($rotating && $previous->{id} eq $recorded);
		return $self->check_result($name, 'failed', sprintf(
			"the static seal key in the vault derives to id #C{%s}, but the server ".
			"last unsealed with key id #C{%s}.  Deploying would replace the key ".
			"file the server needs, and its data could not be decrypted again.  The ".
			"vault's key was most likely generated fresh by a secrets fix, or ".
			"restored from the wrong escrow copy.  Restore the key with id #C{%s} ".
			"(write it with printf %%s, never echo), and run this check again.",
			$current_id, $recorded, $recorded
		)) unless $matches;
	} else {
		# No running static server is on record, so this deploy starts the
		# static seal: a migration from Shamir, or a new server.  The key must
		# exist outside the provider before anything is wrapped under it.
		my $escrow = $helpers->openbao_vault_secret($env, 'openbao/seal/escrow');
		return $self->check_result($name, 'failed', sprintf(
			"this deploy starts the static seal (a migration from Shamir, or a new ".
			"server), and %s.  Escrow the key first with ".
			"#c{genesis <env> do openbao-rotate-seal-key escrow --escrow-target <vault>}, ".
			"which copies it to a second vault, checks the copy by SHA-256, and ".
			"records the escrow.",
			$escrow
				? "the escrow record names key id #C{".($escrow->{id} // 'none')."}, not ".
				  "the current key's id #C{$current_id}"
				: "no verified escrow of the current key (id #C{$current_id}) is recorded"
		)) unless $escrow && ($escrow->{id} // '') eq $current_id;

		# The rotation addon refuses to escrow into this environment's own
		# OpenBao, but a record written some other way could still name it.
		# Only addresses are compared, so the check stays offline.  The
		# director's hosts are its static IP and, when the env files do not
		# set one, the OpenBao address the last deploy recorded.
		my @own = $helpers->openbao_own_hosts($env);
		my $is_own = sub { my ($h) = @_; return defined($h) && grep {$_ eq $h} @own };
		return $self->check_result($name, 'failed', sprintf(
			"the escrow record names #C{%s}, which is this environment's own OpenBao, so ".
			"the key would have no copy outside the server it unseals.  Escrow the key ".
			"again with #c{genesis <env> do openbao-rotate-seal-key escrow --escrow-target <vault>}, ".
			"naming a vault other than this environment's OpenBao.",
			$escrow->{url}
		)) if $is_own->($helpers->openbao_url_host($escrow->{url}));

		# An escrow held in place made no copy: the vault it names is the one
		# the env deployed from when it was recorded.  Once the env deploys
		# from another vault, or from its own OpenBao, that record no longer
		# shows a key held outside the server, so the copy has to be made.
		my $deploying = eval { $env->vault->url } // '';
		my $in_place = $escrow->{in_place}
			|| ($deploying ne '' && $helpers->openbao_normalized_url($escrow->{url})
				eq $helpers->openbao_normalized_url($deploying));
		if ($in_place) {
			my $moved = defined($escrow->{deploying_url}) && $deploying ne ''
				&& $helpers->openbao_normalized_url($escrow->{deploying_url})
					ne $helpers->openbao_normalized_url($deploying);
			return $self->check_result($name, 'failed', sprintf(
				"the escrow of the current key is held in place in #C{%s}, so no copy of ".
				"the key was made, and %s.  Copy the key into #C{%s} and check it by SHA-256 ".
				"with #c{genesis <env> do openbao-rotate-seal-key escrow --escrow-target %s} ".
				"before deploying.",
				$escrow->{target} // $escrow->{url} // 'unknown',
				$moved
					? "this environment now deploys from #C{$deploying}"
					: "this environment deploys from its own OpenBao at #C{$deploying}",
				$escrow->{target} // $escrow->{url} // 'unknown',
				$escrow->{target} // '<vault>'
			)) if $moved || $is_own->($helpers->openbao_url_host($deploying));
		}
	}

	return $self->check_result($name, 'warning',
		"the previous static seal key is the same as the current key, so the ".
		"rotation has not replaced the key yet"
	) if $previous && !$rotating;
	return $self->check_result($name, 'passed',
		"$mode_label, rotation in progress (previous key present)"
	) if $rotating;
	return $self->check_result($name, 'passed', sprintf(
		"%s, key id %s%s", $mode_label, $current_id,
		$recorded ? '' : ', escrow verified'
	));
}

# openbao_seal_helpers - the package holding the OpenBao seal helpers
sub openbao_seal_helpers {
	my ($self) = @_;
	my $pkg = 'Genesis::Hook::Features::BOSH';
	require( $self->env->kit->path('hooks/features.pm') )
		unless $pkg->can('openbao_seal_state');
	return $pkg;
}

# }}}

# check_version_compatibility - Validate kit version upgrade compatibility {{{
sub check_version_compatibility {
	my ($self) = @_;
	my $last_version = $self->exodus_data->{kit_version};
	if ($last_version) {
		if (!new_enough($last_version, "3.0.0")) {
			$self->start_check('version upgrade compatibility');
			if (!new_enough($last_version, "2.3.0")) {
				return $self->check_result(
					'version upgrade compatibility',
					'warning',
					"forcing incompatible upgrade due to FORCE_INCOMPATIBLE_UPGRADE being set",
				) if $self->env->exodus_lookup('FORCE_INCOMPATIBLE_UPGRADE', '');
				return $self->check_result(
					'version upgrade compatibility',
					'failed',
					"please upgrade to at least bosh kit 2.3.0 before upgrading to v3.x.x",
				);
			}
			return $self->check_result('version upgrade compatibility', 'passed');
		}
	}
	return 1;
}

# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
