package Genesis::Hook::PostDeploy::BOSH v5.0.1;

use v5.20;
use warnings;

# Only needed for development
BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

use parent qw(Genesis::Hook::PostDeploy);

use Genesis qw/info error warning run load_yaml_file/;
use Genesis::Term qw/in_controlling_terminal/;
use Genesis::UI qw/prompt_for_boolean/;

# init - Initialize the hook and check minimum Genesis version {{{
sub init {
	my $class = shift;
	my $obj = $class->SUPER::init(@_);
	$obj->check_minimum_genesis_version('3.1.0-rc.4');
	return $obj;
}

# }}}

# deploy_successful - Check if deployment was successful {{{
sub deploy_successful {
	my $self = shift;
	return ($self->{rc} // 255) == 0;
}

# }}}

# _upload_dns_runtime_config - Generate and upload the bosh-dns runtime config {{{
# to the just-deployed director by invoking the runtime-config hook directly.
#
# The genesis lib base-class `upload_runtime_configs` is an intentional no-op
# stub ("TBD: placeholder").  Until the library implements it, this kit method
# routes around the stub by calling run_hook('runtime-config', ...) the same way
# `hooks/addon-runtime-config~rc.pm::perform` does, but non-interactively.
#
# The bosh-dns runtime config is idempotent: `bosh update-runtime-config --name
# dns` overwrites any pre-existing config of the same name, so re-deploying is
# safe.  Failures (e.g. director not yet reachable) emit a warning and allow the
# caller to fall back to `genesis do rc dns -y`.
sub _upload_dns_runtime_config {
	my ($self) = @_;

	my $env = $self->env;

	my $ok = eval {
		$env->run_hook(
			'runtime-config',
			env         => $env,
			args        => [dns => {}],
			dryrun      => 0,
			interactive => 0,
			remove      => 0,
			print       => 0,
		);
		1;
	};
	if (!$ok || $@) {
		my $err = $@ // 'unknown error';
		$err =~ s/\s+$//;
		warning(
			"Could not auto-upload bosh-dns runtime config (%s).\n".
			"Run manually: #C{genesis do rc dns -y}",
			$err
		);
		return 0;
	}
	return 1;
}

# }}}

# _post_deploy_steps - the post-deployment steps, in execution order {{{
#
# Each step is a hashref: {id, label, method, retry, causes, needs, blocked,
# blocked_retry}.
# The retry command is what the operator runs to complete that step by hand
# once the cause is fixed, and it is the reason this list carries labels at
# all: the bail genesis prints when a hook fails names only the hook, so
# anything the operator needs in order to recover has to come from here.
#
# `causes` is optional text naming the usual reasons the step fails, shown
# to the operator alongside the error the step died with.
#
# `blocked` is optional text saying why the step must wait for its
# prerequisites, shown when a `skip` policy keeps it from running.
#
# `blocked_retry` is an optional retry command that replaces `retry` when a
# `skip` policy keeps the step from running, for a step whose own retry
# would bypass the prerequisite that blocked it.
#
# A step method that fails can name the exact commands that retry it, by
# setting $self->{step_retries} to a list of them, and the summary then
# shows those in place of `retry`.
#
# `needs` maps a prerequisite step id to the policy applied when that
# prerequisite fails (or was itself blocked):
#
#   skip  - do not run this step; report it as blocked, with its retry
#           command, and block anything that in turn needs it
#   run   - run anyway, recording a note that a prerequisite had failed
#   abort - stop the whole post-deploy at this point
#
# List order is execution order and therefore also the dependency order:
# `needs` may only reference earlier ids (validated at run time).
#
# The one edge today: the dns runtime config names the bosh-dns release,
# but `bosh update-runtime-config` does not verify releases exist -- that
# happens at workload-deploy time.  Uploading the release first and
# blocking the config on it means the director can never hold a dns config
# whose release is missing, the state that surfaces much later as
# "Release 'bosh-dns' doesn't exist" on the first workload deploy.  The
# reverse failure (release present, config absent) is harmless.
#
# The stemcell upload needs the cpi-config upload for a similar reason.  A
# stemcell uploaded while the director holds no cpi config is registered
# for the default CPI only.  Once the cpi config lands, a deployment that
# names a CPI cannot use that stemcell, and a deployment that asks for
# 'latest' resolves to it and fails its stemcell check.  An environment
# without a cpi config is not held up, because the cpi-config step then
# succeeds without uploading anything.
#
# Note that update_director_network_config reports failure by bailing from
# inside the cloud-config hook rather than by returning, so its result is
# always undef today.  It is listed anyway: the list is what makes the set
# of post-deploy steps explicit, and if the base class ever grows a return
# value it is already wired up.
sub _post_deploy_steps {
	return (
		{ id     => 'cpi-config',
			label  => 'cpi-config upload',
			method => 'upload_director_cpi_config',
			retry  => '%s deploy',
			causes => 'the director is unreachable, or the config server (credhub) has no value for a cpi-config variable such as the PVE API token' },
		{ id     => 'cloud-config',
			label  => 'director network space + cloud-config',
			method => 'update_director_network_config',
			retry  => '%s deploy',
			causes => 'the vault is sealed or unreachable, the token lacks access to the exodus path, or the director refused the cloud config' },
		{ id     => 'rc-releases',
			label  => 'runtime-config releases',
			method => 'upload_runtime_config_releases',
			retry  => '%s deploy',
			causes => 'the release URL is unreachable from the director, or its sha1 does not match' },
		{ id     => 'dns-rc',
			label  => 'bosh-dns runtime config',
			method => '_upload_dns_runtime_config',
			retry  => '%s do rc dns -y',
			causes => 'the director is unreachable, or the runtime-config hook could not render the config',
			needs  => { 'rc-releases' => 'skip' } },
		{ id     => 'stemcells',
			label  => 'stemcell upload',
			method => 'upload_stemcells',
			# The step names its own retries once it has read the pins; this
			# is for a step that dies before then, when it can't tell whether
			# a version is pinned, and the addon would offer the newest one.
			retry  => '%s deploy',
			blocked_retry => '%s deploy',
			causes => 'bosh.io or the pinned stemcell URL is unreachable, bosh.io does not list the pinned version, or the director refused the upload',
			needs  => { 'cpi-config' => 'skip' },
			blocked => 'a stemcell uploaded before the director has its cpi config is registered for the default CPI only, and no deployment that names a CPI can use it' },
		{ id     => 'openbao-seal-type',
			label  => 'OpenBao seal type check',
			method => '_check_openbao_seal_type',
			retry  => '%s do openbao-status',
			causes => 'the deployed openbao release predates static seal support (0.3.x silently ignores the seal properties), or the seal mode changed without the migration runbook' },
	);
}

# }}}
# _validate_post_deploy_steps - reject malformed step lists {{{
#
# Violations here are developer errors in the list above, not runtime
# conditions, so they die immediately rather than turning into a
# half-executed post-deploy.
sub _validate_post_deploy_steps {
	my ($self, @steps) = @_;
	my %seen;
	for my $step (@steps) {
		for my $key (qw/id label method retry/) {
			die "post-deploy step is missing '$key'\n" unless defined $step->{$key};
		}
		my $id = $step->{id};
		die "duplicate post-deploy step id '$id'\n" if $seen{$id}++;
		for my $dep (sort keys %{$step->{needs} // {}}) {
			die "post-deploy step '$id' needs '$dep', which is not an earlier step\n"
				unless $seen{$dep};
			my $policy = $step->{needs}{$dep};
			die "post-deploy step '$id' has unknown policy '$policy' for '$dep'\n"
				unless $policy =~ /^(skip|run|abort)$/;
		}
	}
	return 1;
}

# }}}
# _run_post_deploy_steps - execute steps, honoring dependency policies {{{
#
# Returns {failed, skipped, notes, aborted}: failed and skipped are lists
# of {id, label, retry} (a failed entry adds `causes` when the step has
# them, `error` when the step died rather than returning false, and
# `retries` when the step named its exact retry commands; skipped entries
# add `because`, the id of the blocking step, or 'abort', and `blocked`
# when the step says why it waits, and their retry is the step's
# `blocked_retry` when it has one); notes are {id, label, because}
# for steps that ran under a `run` policy despite a failed prerequisite;
# aborted is the id of the step whose abort edge fired, if any.  A skip is
# announced when it happens, as well as in the summary perform() prints.
#
# Each step runs inside an eval, because Genesis' bail() dies inside one
# and a die in an early step would otherwise take every later step with it.
# A die is recorded as a failure with its error text and the remaining steps
# carry on under their dependency policies.  An operator's signal (the
# "Interrupted by user" family the steps raise from their handlers) is not
# a step failure and passes through untouched.
#
# Genesis' convention for step methods is 1 on success, 0 on failure, and
# a bare return (undef) for "nothing to do" -- upload_stemcells returns
# undef when an operator declines the interactive prompt, so only a
# DEFINED false result is a failure, and a noop never blocks dependents.
sub _run_post_deploy_steps {
	my ($self, @steps) = @_;
	$self->_validate_post_deploy_steps(@steps);

	my (%status, @failed, @skipped, @notes, $aborted);
	STEP: for my $i (0..$#steps) {
		my $step = $steps[$i];
		my ($id, $label, $retry) = @{$step}{qw/id label retry/};
		for my $dep (sort keys %{$step->{needs} // {}}) {
			next unless ($status{$dep} // '') =~ /^(failed|skipped)$/;
			my $policy = $step->{needs}{$dep};
			if ($policy eq 'abort') {
				$aborted = $id;
				push @skipped, map {
					+{id => $_->{id}, label => $_->{label}, retry => $_->{retry},
						because => 'abort'}
				} @steps[$i..$#steps];
				last STEP;
			} elsif ($policy eq 'skip') {
				$status{$id} = 'skipped';
				push @skipped, {id => $id, label => $label,
					retry => $step->{blocked_retry} // $retry,
					because => $dep,
					(defined $step->{blocked} ? (blocked => $step->{blocked}) : ())};
				my ($prereq) = grep {$_->{id} eq $dep} @steps;
				info("[[  - >>#Y{not running the %s}, because the %s did not succeed",
					$label, $prereq->{label});
				next STEP;
			} else { # run
				push @notes, {id => $id, label => $label, because => $dep};
			}
		}
		my $method = $step->{method};
		my ($result, $error);
		delete $self->{step_retries};
		unless (eval { $result = $self->$method(); 1 }) {
			$error = $@ || "unknown error\n";
			die $error if $error =~ /^(?:Interrupted by user|Terminated|Hung up|Quit)\s*$/;
			$error =~ s/\s+$//;
			$result = 0;
		}
		my $retries = delete $self->{step_retries};
		$status{$id} = !defined($result) ? 'noop' : $result ? 'ok' : 'failed';
		push @failed, {
			id => $id, label => $label, retry => $retry,
			(defined $step->{causes} ? (causes => $step->{causes}) : ()),
			(defined $error ? (error => $error) : ()),
			((ref($retries) eq 'ARRAY' && @$retries) ? (retries => [@$retries]) : ()),
		} if $status{$id} eq 'failed';
	}
	return {
		failed  => \@failed,
		skipped => \@skipped,
		notes   => \@notes,
		aborted => $aborted,
	};
}

# }}}
# perform - Execute post-deployment tasks for BOSH environments {{{
sub perform {
	my ($self) = @_;
	my $report;
	if ($self->deploy_successful) {
		my $env = $self->env;

		# Run the steps under their dependency policies, collecting what
		# failed and what was blocked rather than stopping at the first
		# failure: an operator who has to come back and finish by hand
		# wants the whole list.
		$report = $self->_run_post_deploy_steps($self->_post_deploy_steps);

		# Provide usage assistance (aka help)
		my $usage = '';
		my @usage_args = ();
		my $need_self = $self->env->use_create_env ? '' : ' --self';
		my $cmd_with_env = $self->env->get_call_path_with_env();
		# The upload-stemcells addon does not wait for the cpi config, so it
		# is not offered when the stemcell step was blocked by it.  While the
		# environment pins a version, the addon is offered only with that
		# version, since without one it offers the newest stemcell first, and
		# when the pins can't be read, it isn't offered at all.
		my $stemcells_blocked = grep {$_->{id} eq 'stemcells'} @{$report->{skipped}};
		my ($pins, $unresolved) = $stemcells_blocked ? () : eval { ($self->_pinned_stemcells)[0, 2] };
		my @pin_retries = $pins ? map {$self->_pin_retry_command($_)} @$pins : ();
		$usage .= "\n".
			"For details about the deployment, run\n".
			"[[  >>#G{%s info}\n\n".
			"To run bosh command against this BOSH director, as an adminstrator, run\n".
			"[[  >>#G{%s bosh$need_self <cmd> <options>}\n\n";
		@usage_args = ($cmd_with_env) x 2;
		if (@pin_retries) {
			$usage .= sprintf("The deploy uploads the %s this environment pins.  To upload %s by hand, run\n",
				@pin_retries == 1 ? 'stemcell' : 'stemcells', @pin_retries == 1 ? 'it' : 'one').
				join('', map {"[[  >>#G{%s}\n"} @pin_retries)."\n";
			push @usage_args, @pin_retries;
		} elsif ($pins && !@{$unresolved // []}) {
			$usage .= "You can upload stemcells (you'll need at least one) by running\n".
				"[[  >>#G{%s do upload-stemcells}\n\n";
			push @usage_args, $cmd_with_env;
		}
		$usage .=
			"This BOSH director provides a Credhub secrets store.\n\n".
			"You can run credhub commands directly through Genesis by running\n".
			"[[  >>#G{%s credhub$need_self <cmd> <options>}\n\n";
		push @usage_args, $cmd_with_env;

		if ($env->has_feature('vault-credhub-proxy')) {
			$usage .=
				"It also provides a vault-credhub-proxy server, which allows you to ".
				"access credhub via #C{safe}.  To login, run\n".
				"[[  >>#G{%s do vault-proxy-login}\n\n";
			push @usage_args, $cmd_with_env
		}
		info($usage, @usage_args);

		$self->_openbao_health_hint if $env->has_feature('openbao');
	}

	my @failed  = @{ $report ? $report->{failed}  : [] };
	my @skipped = @{ $report ? $report->{skipped} : [] };
	return $self->done(1) unless @failed || @skipped;

	# The director is deployed and its exodus data is already recorded; what
	# failed is the configuration applied to it afterwards.  Returning false
	# makes genesis bail, so this exits non-zero instead of leaving a
	# half-configured director behind a successful-looking deploy -- the
	# failure otherwise resurfaces much later as an unrelated-looking error
	# in the first workload deployed against it.  A skipped step counts the
	# same way: it is work the director is still missing, deliberately not
	# attempted because its prerequisite failed.
	my %label = map {($_->{id} => $_->{label})} @failed, @skipped;
	my $cmd = $self->env->get_call_path_with_env;
	error(
		"\nThe deployment succeeded, but %d post-deploy step(s) did not:\n%s\n\n".
		"The director is up and its exodus data is recorded.  Fix the cause, ".
		"then either re-run the deploy or complete the steps individually with ".
		"the commands above.",
		scalar(@failed) + scalar(@skipped),
		join("\n",
			(map {
				my @retries = $_->{retries} ? @{$_->{retries}} : (sprintf($_->{retry}, $cmd));
				sprintf("[[  - >>#R{%s} - retry with #G{%s}",
					$_->{label}, shift @retries).
				join('', map {sprintf("\n[[      >>and #G{%s}", $_)} @retries).
				(defined $_->{error}
					? sprintf("\n[[      >>it failed with: %s", $_->{error} =~ s/\n/ /gr)
					: '').
				(defined $_->{causes}
					? sprintf("\n[[      >>likely causes: %s; check these first", $_->{causes})
					: '')
			} @failed),
			(map {
				sprintf("[[  - >>#Y{%s} - not run (%s); once fixed, #G{%s}",
					$_->{label},
					$_->{because} eq 'abort'
						? 'post-deploy aborted'
						: 'blocked by '.($label{$_->{because}} // $_->{because}),
					sprintf($_->{retry}, $cmd)).
				(defined $_->{blocked}
					? sprintf("\n[[      >>it waits because %s", $_->{blocked})
					: '')
			} @skipped),
		)
	);

	return $self->done(0);
}

# }}}

# _openbao_health_hint - Report colocated OpenBao state after a deploy {{{
# No auto-init and no auto-unseal here - unseal keys and the root token are
# operator custody, never stored on or supplied to the VM automatically.
sub _openbao_health_hint {
	my ($self) = @_;
	my $env = $self->env;

	my $ip = $env->lookup('params.static_ip') or return 0;
	my $port = $env->lookup('params.openbao_port', 8200);
	my $url = "https://$ip:$port";
	my $cmd_with_env = $env->get_call_path_with_env();

	my ($code) = run(
		{stderr => 0},
		'curl', '-sk', '-o', '/dev/null', '-w', '%{http_code}',
		'-m5', "$url/v1/sys/health"
	);
	$code //= '';

	# The seal type changes what "sealed" means: a Shamir server is sealed
	# after every restart until an operator unseals it, while a static
	# server unseals itself, so a sealed static server is a fault.
	my $seal = ($code =~ /^(200|429|473|501|503)$/)
		? eval { $self->openbao_seal_helpers->openbao_seal_status($env) }
		: undef;
	my $seal_type = ($seal && $seal->{type}) || 'unknown';

	if ($code eq '503' && $seal && $seal->{migration}) {
		warning(
			"The colocated OpenBao server at %s is sealed with a #Y{seal ".
			"migration pending} (it reports a #c{%s} seal).  A plain unseal is ".
			"refused until the migration is completed with three keys submitted ".
			"with #c{migrate} set, or backed out; follow the seal migration ".
			"runbook in the kit's docs/openbao-operations.md.",
			$url, $seal_type
		);
	} elsif ($code eq '503' && $seal && $seal_type ne 'shamir') {
		warning(
			"The colocated OpenBao server at %s has a #c{%s} seal and is ".
			"#R{sealed}.  A static seal unseals the server whenever its job ".
			"starts, so this is a fault.  Restart the openbao job on the ".
			"director, and see #C{%s do openbao-unseal} for what to check if it ".
			"stays sealed.",
			$url, $seal_type, $cmd_with_env
		);
	} elsif ($code eq '501') {
		info(
			"This director hosts a colocated OpenBao server at #C{%s}, which is ".
			"#Y{not yet initialized}.  To initialize it, run\n".
			"[[  >>#G{%s do openbao-init}\n\n".
			"[[#Yiu{Note:} >>the unseal keys and root token are printed exactly ".
			"once.  Capture rules: #C{umask 077}; log via #C{script(1)} to a ".
			"#C{0600} file - never a tmux pane, never /tmp.\n",
			$url, $cmd_with_env
		);
	} elsif ($code eq '503') {
		info(
			"The colocated OpenBao server at #C{%s} is #Y{sealed} (expected ".
			"after a VM restart or recreate).  To unseal it, run\n".
			"[[  >>#G{%s do openbao-unseal}\n",
			$url, $cmd_with_env
		);
	} elsif ($code eq '200') {
		info(
			"The colocated OpenBao server at #C{%s} is #G{initialized and ".
			"unsealed}%s.  Check it anytime with #G{%s do openbao-status}.\n",
			$url, ($seal ? " with a #c{$seal_type} seal" : ''), $cmd_with_env
		);
	} elsif ($code =~ /^(429|473)$/) {
		# This deployment colocates a single OpenBao node, so standby is
		# never a healthy state: it means the node cannot elect itself
		# leader (reads work, writes fail).  Seen in the wild after a
		# create-env recreate of a pre-0.3.1 deployment changed the BOSH
		# instance id out from under the persisted raft configuration.
		warning(
			"The colocated OpenBao server at %s is unsealed but reports ".
			"#Y{standby} (health returned '%s').  On this single-node ".
			"deployment that means it cannot become leader - reads work ".
			"but #R{writes will fail}.  Check with #C{%s do openbao-status}, ".
			"and see 'Raft Recovery After create-env Recreate' in the kit's ".
			"docs/openbao-operations.md for the peers.json recovery.",
			$url, $code, $cmd_with_env
		);
	} else {
		warning(
			"Could not reach the colocated OpenBao server at %s ".
			"(health returned '%s').  Check the #c{openbao} job on the ".
			"director, then run #C{%s do openbao-status}.",
			$url, $code, $cmd_with_env
		);
	}
	return 1;
}

# }}}

# _check_openbao_seal_type - the running seal must match the chosen mode {{{
#
# BOSH silently drops properties a job does not declare, so a static mode
# deployed with an openbao release older than 0.4.0 quietly keeps the
# Shamir seal.  This compares the type the server reports with the env's
# seal mode and fails the post-deploy when they differ.  A pending seal
# migration is the expected in-between state of the migration runbook, so
# it passes.  Without the openbao feature, or with the server unreachable
# (the health hint reports that), there is nothing to check.
sub _check_openbao_seal_type {
	my ($self) = @_;
	my $env = $self->env;
	return undef unless $env->has_feature('openbao');

	my $helpers = $self->openbao_seal_helpers;
	my $state   = $helpers->openbao_seal_state($env);
	my $mode    = $state->{mode};
	my $status  = $helpers->openbao_seal_status($env) or return undef;
	my $type    = $status->{type} // 'unknown';

	if ($status->{migration}) {
		# A migration is only ever expected when the operator chose the mode
		# in the env file.  One that starts on a default or a recorded mode is
		# an accident, and the server stays sealed until someone acts.
		unless (($state->{source} // '') eq 'param') {
			error(
				"OpenBao reports a pending seal migration (now a #c{%s} seal, while ".
				"this environment renders #c{%s}), but #c{params.openbao_seal} is not ".
				"set, so nobody chose this migration.  Back it out: remove the seal ".
				"stanza from the rendered openbao.hcl on the director, restart the ".
				"job, unseal with the Shamir shares, and set #c{openbao_seal: shamir} ".
				"before the next deploy.  See the static seal runbook in ".
				"docs/openbao-operations.md.", $type, $mode
			);
			return 0;
		}
		info(
			"OpenBao reports a pending seal migration (now a #c{%s} seal, while ".
			"this environment selects #c{%s}); finish it with the seal migration ".
			"runbook.", $type, $mode
		);
		return 1;
	}

	if ($type ne $mode) {
		error(
			"OpenBao reports a #R{%s} seal, but this environment selects #C{%s} ".
			"(#c{params.openbao_seal}).",
			$type, $mode
		);
		return 0;
	}

	$self->_record_openbao_static_key_id
		if $type eq 'static' && !$status->{sealed};
	return 1;
}

# }}}
# _record_openbao_static_key_id - note the key a running static server uses {{{
#
# Once a static server is up and unsealed after a deploy, the key that deploy
# rendered is the key the server's data is wrapped under (during a rotation,
# the server re-wraps under it on that unseal).  Its id, which is a truncated
# hash and not secret, goes into the exodus data as openbao_static_key_id.
# The check hook compares the vault's key with it before every later deploy,
# so a key that a secrets fix regenerated, or one restored from the wrong
# escrow copy, never replaces the key file the server needs.  Genesis
# rewrites the exodus data on every deploy, so this runs after each one.  A
# failure here is only a warning: without the record, the next deploy must
# show a verified escrow of the current key instead.
sub _record_openbao_static_key_id {
	my ($self) = @_;
	my $env = $self->env;
	my $helpers = $self->openbao_seal_helpers;
	my $current = $helpers->openbao_vault_secret($env, 'openbao/seal/static');
	my $id = $current ? $helpers->openbao_static_key_id($current->{key}) : undef;
	unless ($id) {
		warning("Could not derive the id of #C{openbao/seal/static:key}; the exodus data does not record it.");
		return 0;
	}
	my $path = $env->exodus_base =~ s{/{2,}}{/}gr;
	my ($out, $rc, $err) = eval {
		$env->vault->query({stderr => 0}, 'set', $path, "openbao_static_key_id=$id")
	};
	my $stored = $rc ? undef : eval { $env->vault->get($path, 'openbao_static_key_id') };
	if (!defined($stored) || $stored ne $id) {
		warning(
			"Could not record the static seal key id in the exodus data (%s).  The ".
			"next deploy needs a verified escrow of the current key instead.",
			($err // $@ // '') =~ s/\s+\z//r || 'the read-back did not match'
		);
		return 0;
	}
	info("Recorded static seal key id #C{%s} in the exodus data.", $id);
	return 1;
}

# openbao_seal_helpers - the package holding the OpenBao seal helpers {{{
sub openbao_seal_helpers {
	my ($self) = @_;
	my $pkg = 'Genesis::Hook::Features::BOSH';
	require( $self->env->kit->path('hooks/features.pm') )
		unless $pkg->can('openbao_seal_state');
	return $pkg;
}

# }}}
# upload_director_cpi_config - Refuse an inline director-cpi PVE entry that carries a plaintext credential {{{
#
# Genesis uploads bosh-configs.director-cpi.cpis to the director as it
# resolves, without running the cpi-config hook.  An (( vault )) value there
# is entombed into the director's own CredHub and arrives as an absolute
# ((/...)) reference, but a literal, or any other expression such as
# (( grab params.pve_api_token )), resolves to the credential itself, which
# would then sit in the director's cpi config in plaintext.
#
# So before the upload this reads the block the way Genesis does, through
# lookup_entombed_self, and applies the cpi-config hook's own credential rule
# to every entry whose resolved type is pve, which also catches an entry whose
# type was an expression the check hook couldn't judge.  A cpi config accepts
# only absolute names, so a reference has to be absolute too.  Any violation
# fails the step and nothing is uploaded, so the director keeps its previous
# cpi config until the env file is fixed and redeployed.
#
# Genesis skips the whole step when the env has no CPI config enabled, so
# that case is forwarded before anything is looked up.
sub upload_director_cpi_config {
	my $self = shift;
	return $self->SUPER::upload_director_cpi_config(@_)
		unless $self->env->cpi_enabled;

	my $cpis = $self->env->lookup_entombed_self('bosh-configs.director-cpi.cpis', undef);
	if (ref($cpis) eq 'ARRAY') {
		my $rule = $self->pve_credential_rule;
		my @problems;
		for my $i (0 .. $#$cpis) {
			my $entry = $cpis->[$i];
			next unless ref($entry) eq 'HASH' && ($entry->{type} // '') eq 'pve';
			my $where = "#C{bosh-configs.director-cpi.cpis[$i]}"
				. (defined($entry->{name}) && !ref($entry->{name}) ? " ($entry->{name})" : '');
			push @problems, map {
				"$where #R{properties.$_->{path}} $_->{reason}"
			} $rule->can('pve_credential_violations')->($entry->{properties}, absolute => 1);
		}
		if (@problems) {
			error(
				"Not uploading the director's cpi config, because these PVE credentials ".
				"would be stored in it in plaintext:\n%s\n".
				"Set each one through a single #C{(( vault \"...\" ))} call or an absolute ".
				"#C{((/path))} CredHub reference, and redeploy.",
				join("\n", map { "  - $_" } @problems)
			);
			return 0;
		}
	}
	return $self->SUPER::upload_director_cpi_config(@_);
}

# }}}
# pve_credential_rule - the package holding the PVE credential rule {{{
#
# The rule lives in the cpi-config hook, which applies it to every config it
# writes, so the inline scan can't drift from it.
sub pve_credential_rule {
	my ($self) = @_;
	my $pkg = 'Genesis::Hook::CpiConfig::BOSH';
	require( $self->env->kit->path('hooks/cpi-config.pm') )
		unless $pkg->can('pve_credential_violations');
	return $pkg;
}

# }}}
# upload_runtime_config_releases - Upload releases referenced by the kit's {{{
# runtime configs (notably bosh-dns) to the director.
#
# Genesis uploads the runtime CONFIG (`bosh update-runtime-config`) but NOT the
# releases that config references. Without the release present, the first deploy
# of any workload the bosh-dns addon applies to fails at task creation with
# "Release 'bosh-dns' doesn't exist". The dns runtime config sources its release
# pin (name/version/url/sha1) from bosh-deployment/runtime-configs/dns.yml, so we
# upload exactly that pin here. `bosh upload-release` is idempotent, so re-runs
# are safe.
sub upload_runtime_config_releases {
	my ($self) = @_;
	return unless $self->deploy_successful;

	my $env = $self->env;

	# The bosh-dns runtime config is always uploaded by _upload_dns_runtime_config,
	# so we always need the release present.  The legacy env-file guard
	# `bosh-configs.runtime.dns: true` is no longer needed for this path; we keep
	# the lookup only to honour explicit opt-out: if the key is explicitly set to
	# boolean false, skip the upload.
	my $runtime_opts = $env->lookup('bosh-configs.runtime', undef);
	if (ref($runtime_opts) eq 'HASH' && exists $runtime_opts->{dns}) {
		return unless $runtime_opts->{dns};
	}

	my $dns_yml = $env->kit->path('bosh-deployment/runtime-configs/dns.yml');
	return unless -f $dns_yml;

	my $data = load_yaml_file($dns_yml);
	my $releases = (ref($data) eq 'HASH' && ref($data->{releases}) eq 'ARRAY')
		? $data->{releases} : [];
	return unless @$releases;

	my $bosh = $env->get_target_bosh({self => 1});
	$env->notify("uploading runtime-config releases to the BOSH director");

	my $ok = 1;
	for my $rel (@$releases) {
		next unless $rel->{url};
		info(
			"[[  - >>uploading release #C{%s/%s}...",
			$rel->{name} // '?', $rel->{version} // '?'
		);
		my @args = ('upload-release', $rel->{url});
		push @args, '--sha1', $rel->{sha1} if $rel->{sha1};
		my (undef, $rc) = $bosh->execute(@args);
		# upload-release is idempotent (existing release/version is a no-op); a
		# non-zero rc therefore signals a genuine failure.  Every release is
		# attempted before reporting, so one unreachable URL does not hide
		# the state of the rest.
		if ($rc) {
			error("Failed to upload runtime-config release %s", $rel->{name} // $rel->{url});
			$ok = 0;
		}
	}
	return $ok;
}

# }}}
# upload_stemcells - Upload the stemcell versions this environment pins {{{
#
# Genesis' own upload_stemcells uploads the newest stemcell bosh.io lists
# when the director has none.  A director's workloads should run the
# stemcell line the environment pins, so when the environment pins a
# version, this uploads exactly that version for each pinned os, and never
# the newest one in its place.  A pinned version that is already on the
# director for every CPI it knows is left alone.  Only when the environment
# pins nothing does this upload the newest stemcell, through
# _upload_newest_stemcell, and it says so.
#
# On a director with named CPIs, a stemcell counts as present only when it
# is registered for every one of them.  One registered for the default CPI
# only, which is what an upload made before the cpi config leaves behind,
# or for some of the CPIs, is flagged by _warn_partial_stemcells once the
# uploads are done, so the warning describes the director as the step
# leaves it.
#
# The pins come from _pinned_stemcells.  A pin that carries a URL, which is
# the director's own stemcell on a create-env manifest, is uploaded from
# that URL with its sha1.  A pin that carries only a version is looked up on
# bosh.io, honoring bosh-configs.stemcells.type the way Genesis does.
#
# A pin that fails to upload is retried with its exact command, which this
# prints and hands to the summary through $self->{step_retries}.
#
# Like Genesis, this returns 1 on success, 0 on failure, and undef when an
# operator declines the interactive prompt.
sub upload_stemcells {
	my ($self) = @_;
	return unless $self->deploy_successful;
	my $env = $self->env;

	my ($pins, $loose, $unresolved) = $self->_pinned_stemcells;

	# Until the step knows which pins fail, a failure retries every one, so
	# a step that dies before it uploads, such as when the director can't be
	# reached, never points at the addon without a version while the
	# environment pins one.  A stemcell URL the step can't resolve may pin a
	# version too, so that is retried with a deploy.
	my $cmd = scalar $env->get_call_path_with_env;
	$self->{step_retries} =
		@$pins       ? [map {$self->_pin_retry_command($_)} @$pins] :
		@$unresolved ? ["$cmd deploy"] :
		               ["$cmd do upload-stemcells"];

	my $bosh = $env->get_target_bosh({self => 1});
	$env->notify("checking the stemcells on the BOSH director");

	# The cpi config was uploaded by an earlier step of this same hook, so
	# the director's CPIs are read afresh.
	my %on_director = $bosh->stemcells;
	my @cpis = $bosh->can('cpis') ? $bosh->cpis(refresh => 1) : ();

	# A URL whose variable the manifest doesn't resolve names a stemcell the
	# deploy pinned, but the step can't tell which one, so it uploads nothing
	# in its place, and the newest stemcell least of all.
	warning(
		"The director's own stemcell is declared with the URL #C{%s}, which this ".
		"manifest's bosh-variables don't resolve, so the step can't tell which ".
		"stemcell it pins and uploads none in its place, not even the newest one ".
		"bosh.io lists.  Set the variable in bosh-variables and run #G{%s deploy}, ".
		"or upload the stemcell by hand with #G{%s upload-stemcell --sha1 <sha1> <url>}",
		$_, $cmd, $self->_bosh_command
	) for @$unresolved;

	# What the step offers to upload is recorded here, so the warning about
	# partial stemcells never flags one of them.  ids holds the os@version of
	# each, unnamed counts those whose os@version the step can't read and
	# that did not upload, and tried says whether an upload was attempted.
	my %offered = (ids => {}, unnamed => 0, tried => 0);
	my $result;
	if (@$pins) {
		$result = $self->_upload_pinned_stemcells($bosh, $pins, $loose, \%on_director, \@cpis, \%offered);
	} elsif (@$unresolved) {
		$result = 1;
	} else {
		info(
			"[[  - >>This environment pins no stemcell version (%s), so the newest ".
			"stemcell bosh.io lists is uploaded if the director has no usable one.",
			@$loose ? join(', ', map {$_->{label}} @$loose) : 'its manifest names no stemcell'
		);
		$result = $self->_upload_newest_stemcell($bosh, \%on_director, \@cpis, \%offered);
	}
	$self->_warn_partial_stemcells($bosh, \%on_director, \@cpis, \%offered);
	delete $self->{step_retries} if !defined($result) || $result;
	return $result;
}

# }}}
# _upload_pinned_stemcells - Upload each pin the director lacks for some CPI {{{
#
# Records what it offers to upload in $offered, as upload_stemcells
# describes.  Returns 1 on success, 0 when a pin fails to upload, and undef
# when the operator declines.
sub _upload_pinned_stemcells {
	my ($self, $bosh, $pins, $loose, $on_director, $cpis, $offered) = @_;
	my $env = $self->env;

	my @wanted;
	for my $pin (@$pins) {
		my $id = _pin_id($pin);
		if (defined $id && _on_every_cpi($on_director->{$id}, $cpis)) {
			info("[[  - >>pinned stemcell #C{%s} is already on the director", _pin_label($pin));
			next;
		}
		push @wanted, $pin;
		$offered->{ids}{$id} = 1 if defined $id;
	}
	my @unnamed = grep {!defined _pin_id($_)} @wanted;

	info(
		"[[  - >>#Y{not uploading} %s, because it pins no exact version; upload one ".
		"with #C{%s do upload-stemcells %s@<version>}",
		$_->{label}, scalar $env->get_call_path_with_env, $_->{os} // '<os>'
	) for @$loose;
	$self->_warn_os_mismatch($pins);
	return 1 unless @wanted;

	if (in_controlling_terminal && $self->{interactive}) {
		unless (prompt_for_boolean(sprintf(
			"[[  - >>Upload the pinned %s %s to the director? [y|n] ",
			@wanted == 1 ? 'stemcell' : 'stemcells',
			join(', ', map {_pin_label($_)} @wanted)
		), 1)) {
			$offered->{unnamed} += @unnamed;
			return;
		}
	}

	# Each pin is uploaded inside its own eval, because Genesis bails when
	# bosh.io can't be reached, and one failed pin must not keep the rest
	# from uploading.  Every failure is reported together at the end.
	my $type = scalar $env->lookup('bosh-configs.stemcells.type', undef);
	my @failed;
	$offered->{tried} = 1;
	for my $pin (@wanted) {
		info("[[  - >>uploading pinned stemcell #C{%s} (%s)...", _pin_label($pin), $pin->{source});
		next if eval {
			defined $pin->{url}
				? $self->_upload_stemcell_url($bosh, $pin)
				: $self->_upload_stemcell_version($bosh, $pin, $type);
			1;
		};
		my $error = $@ || "unknown error\n";
		die $error if $error =~ /^(?:Interrupted by user|Terminated|Hung up|Quit)\s*$/;
		$error = "$error" =~ s/\e\[[0-9;]*m//gr =~ s/\[FATAL\]\s*//gr =~ s/\s+/ /gr =~ s/^ | $//gr;
		push @failed, {pin => $pin, error => $error, retry => $self->_pin_retry_command($pin)};
		$offered->{unnamed}++ unless defined _pin_id($pin);
	}
	return 1 unless @failed;

	error(
		"%s did not upload:\n%s",
		@wanted == 1 ? 'The pinned stemcell' : sprintf('%d of %d pinned stemcells', scalar(@failed), scalar(@wanted)),
		join("\n", map {
			sprintf("[[  - >>%s: %s\n[[    >>retry with #G{%s}", _pin_label($_->{pin}), $_->{error}, $_->{retry})
		} @failed)
	);
	$self->{step_retries} = [map {$_->{retry}} @failed];
	return 0;
}

# }}}
# _warn_os_mismatch - Flag pins whose os is not bosh-configs.stemcells.os {{{
#
# Genesis, and the upload-stemcells addon when it is given no os, use
# bosh-configs.stemcells.os as the environment's stemcell os.  A pin on
# another os means the two disagree about which stemcell line this
# director serves.
sub _warn_os_mismatch {
	my ($self, $pins) = @_;
	my $os = scalar $self->env->lookup('bosh-configs.stemcells.os', undef);
	return unless defined $os && !ref($os) && length($os);
	my %seen;
	for my $pinned (grep {defined && $_ ne $os && !$seen{$_}++} map {$_->{os}} @$pins) {
		warning(
			"bosh-configs.stemcells.os is #C{%s}, but this environment pins a #C{%s} ".
			"stemcell.  Genesis and the upload-stemcells addon use #C{%s} when no os is ".
			"named, so set bosh-configs.stemcells.os to #C{%s}, or remove it.",
			$os, $pinned, $os, $pinned
		);
	}
	return;
}

# }}}
# _upload_newest_stemcell - Upload the newest stemcell when none is usable {{{
#
# What Genesis' own upload_stemcells does for an environment that pins no
# version, except that a stemcell counts as present only when it is
# registered for every CPI the director knows.  Genesis counts any stemcell,
# so a director whose only stemcell was uploaded before its cpi config
# would get none it can use.  Interactively, the operator is asked first and
# picks the version; otherwise the newest stemcell bosh.io lists is used.
#
# Records the stemcell it uploads in $offered, as upload_stemcells
# describes.  Returns 1 on success, 0 on failure, and undef when the
# operator declines.
sub _upload_newest_stemcell {
	my ($self, $bosh, $on_director, $cpis, $offered) = @_;
	my $env = $self->env;

	my @usable = grep {_on_every_cpi($_, $cpis)} values %$on_director;
	if (@usable) {
		info("[[  - >>found %d usable %s on the BOSH director",
			scalar(@usable), @usable == 1 ? 'stemcell' : 'stemcells');
		return 1;
	}

	if (in_controlling_terminal && $self->{interactive}) {
		return unless prompt_for_boolean(
			"[[  - >>no usable stemcell found on the BOSH director. Do you want to upload a stemcell? [y|n] ",
			1
		);
	}

	my $type = scalar $env->lookup('bosh-configs.stemcells.type', undef);
	my @available = $bosh->available_stemcells(env => $env, all => 1, type => $type);
	unless (@available) {
		error("No available stemcells found for the IaaS %s", $env->iaas);
		return 0;
	}

	my $selected = $available[0]; # the newest is first
	if ($self->{interactive}) {
		require Service::BOSH::Stemcell;
		$selected = Service::BOSH::Stemcell->select_stemcell(stemcells => \@available, type => $type);
		return unless $selected;
	}

	$offered->{ids}{"$selected->{os}\@$selected->{version}"} = 1;
	$offered->{tried} = 1;
	info("[[  - >>uploading stemcell #C{%s@%s}...", $selected->{os}, $selected->{version});
	unless ($selected->upload($bosh, dryrun => 0)) {
		error("Failed to upload stemcell #C{%s@%s}.", $selected->{os}, $selected->{version});
		return 0;
	}
	return 1;
}

# }}}
# _warn_partial_stemcells - Flag stemcells that some of the director's CPIs lack {{{
#
# On a director with named CPIs, a stemcell registered for the default CPI
# only, or for only some of the CPIs, cannot be used by a deployment that
# names a CPI it lacks, and a deployment that asks for 'latest' can resolve
# to it and fail.  An upload made before the director had its cpi config,
# or a CPI added to the cpi config later, leaves such a stemcell behind.
#
# This runs after the uploads, reading the director's stemcells again when
# the step uploaded anything, so a stemcell the step has just registered
# for every CPI is not flagged.  A stemcell the step offered to upload is
# skipped even when its upload failed or was declined, since the step's
# own retry covers it.
#
# Each flagged stemcell is named with the command that re-uploads it, which
# registers it for every CPI without touching a deployment that uses it.
# Deleting it is offered as well only when it is registered for the default
# CPI alone, so no deployment on a named CPI can be using it, and another
# stemcell of its os is registered for every CPI, so deleting it leaves the
# director one it can use.  It is never offered when the step failed to
# upload a pin whose os@version it can't read, since any flagged stemcell
# could be that pin.  Nothing is deleted here.
sub _warn_partial_stemcells {
	my ($self, $bosh, $on_director, $cpis, $offered) = @_;
	return unless @$cpis;
	my $stemcells = $on_director;
	if ($offered->{tried}) {
		my %now;
		unless (eval { %now = $bosh->stemcells; 1 }) {
			my $error = ($@ || 'unknown error') =~ s/\e\[[0-9;]*m//gr =~ s/\s+/ /gr =~ s/^ | $//gr;
			warning(
				"Could not read the director's stemcells again after the upload, so the ".
				"stemcells that some of its CPIs lack were not checked: %s", $error
			);
			return;
		}
		$stemcells = \%now;
	}
	my %usable_os = map {($_->{os} // '' => 1)} grep {_on_every_cpi($_, $cpis)} values %$stemcells;
	my $bosh_cmd = $self->_bosh_command;
	for my $id (sort keys %$stemcells) {
		my $stemcell = $stemcells->{$id};
		next if $offered->{ids}{$id} || _on_every_cpi($stemcell, $cpis);
		my %has = map {($_ => 1)} @{$stemcell->{cpis} // []};
		my @missing = grep {!$has{$_}} @$cpis;
		my @has = grep {$_ ne '<default>'} sort keys %has;
		my $deletable = !@has && !$offered->{unnamed} && $usable_os{$stemcell->{os} // ''};
		my $reupload = $self->_pin_retry_command({os => $stemcell->{os}, version => $stemcell->{version}});
		my @names = sort keys %{$stemcell->{names} // {}};
		@names = ($stemcell->{name}) unless @names;
		for my $name (grep {defined} @names) {
			warning(
				"The director holds stemcell #C{%s/%s} for %s only, so a deployment ".
				"on CPI %s cannot use it, and one that asks for 'latest' can ".
				"resolve to it and fail.  Re-upload it, which registers it for every ".
				"CPI, with #G{%s}%s",
				$name, $stemcell->{version},
				@has ? 'CPI '._join_names('and', @has) : 'the default CPI',
				_join_names('or', @missing),
				$reupload,
				$deletable ? sprintf(
					"\nOr, since the director has another %s stemcell that every CPI can ".
					"use, delete it once no deployment uses it with #G{%s delete-stemcell %s/%s}",
					$stemcell->{os}, $bosh_cmd, $name, $stemcell->{version}
				) : ''
			);
		}
	}
	return;
}

# }}}
# _join_names - Join names as "a, b, or c", with the given last word {{{
sub _join_names {
	my ($word, @names) = @_;
	return join('', @names) if @names < 2;
	return "$names[0] $word $names[1]" if @names == 2;
	return join(', ', @names[0..$#names-1]).", $word $names[-1]";
}

# }}}
# _on_every_cpi - Whether a director stemcell is registered for every CPI {{{
#
# A director with no named CPIs registers stemcells for its default CPI,
# so there any stemcell counts.
sub _on_every_cpi {
	my ($stemcell, $cpis) = @_;
	return 0 unless $stemcell;
	my %has = map {($_ => 1)} @{$stemcell->{cpis} // []};
	return !grep {!$has{$_}} @$cpis;
}

# }}}
# _pin_id - The os@version key a pin has on the director, if it is known {{{
sub _pin_id {
	my ($pin) = @_;
	return (defined $pin->{os} && defined $pin->{version})
		? "$pin->{os}\@$pin->{version}"
		: undef;
}

# }}}
# _bosh_command - How an operator runs bosh against this director {{{
#
# A create-env director is the environment's own target, and one deployed
# by another director is reached with --self.
sub _bosh_command {
	my ($self) = @_;
	my $env = $self->env;
	return join(' ', scalar($env->get_call_path_with_env), 'bosh',
		($env->use_create_env ? () : '--self'));
}

# }}}
# _pin_retry_command - The command that uploads one pin by hand {{{
#
# A URL pin is uploaded from its URL with its sha1, through bosh itself.  A
# version pin goes through the upload-stemcells addon with that exact
# version, which looks it up on bosh.io the way this step does.  Neither is
# offered while the director lacks its cpi config, because the step does
# not run then.  The URL is quoted for the shell, so the command can be
# pasted as it is.
sub _pin_retry_command {
	my ($self, $pin) = @_;
	my $env = $self->env;
	my $cmd = scalar $env->get_call_path_with_env;
	unless (defined $pin->{url}) {
		return sprintf('%s do upload-stemcells %s@%s', $cmd, $pin->{os}, $pin->{version});
	}
	my $url = $pin->{url};
	my $remote = $url =~ m{^https?://};
	$url =~ s{^file://}{} unless $remote;
	return join(' ',
		$self->_bosh_command, 'upload-stemcell',
		(($remote && defined $pin->{sha1}) ? ('--sha1', _shell_quote($pin->{sha1})) : ()),
		_shell_quote($url)
	);
}

# }}}
# _shell_quote - A word quoted so any POSIX shell or zsh reads it as one word {{{
#
# A URL can hold ? or *, which zsh rejects as a glob with no match, and &,
# which backgrounds the command in any shell, and a path can hold a space.
# A word made only of characters no shell treats specially is left as it
# is, and anything else is single-quoted.
sub _shell_quote {
	my ($word) = @_;
	return $word if $word =~ m{^[A-Za-z0-9_\-./:=@%+,]+$};
	return "'".($word =~ s/'/'\\''/gr)."'";
}

# }}}
# _pinned_stemcells - The stemcells this environment pins, and those it doesn't {{{
#
# Returns two array refs.  The first holds a pin per stemcell, each
# {os, version, name, url, sha1, source}, with only the keys that are known.
# The second holds each declared stemcell that pins no exact version, as
# {label, os}, where label describes it for the output and os is left out
# when it isn't known.  The third holds each stemcell URL that refers to a
# ((variable)) the manifest's bosh-variables don't resolve, as written.
#
# The rendered manifest is the source of truth, because the kit's overlays
# decide what it says.  A director-deployed BOSH declares its stemcell in
# the stemcells block, where params.stemcell_version sets the version and
# defaults to 'latest', and the jammy and resolute features change the os.
# A version is a pin only when it is an exact version number, so 'latest'
# and '1.latest' are not.  A create-env BOSH declares its own stemcell under
# resource_pools as a URL and sha1, which on PVE come from the stemcell_url
# and stemcell_sha1 params through bosh-variables, and on other IaaSes from
# the kit's bosh-deployment defaults.  That stemcell is a pin, since it is
# the exact artifact the director runs, unless it is a bosh.io download URL
# with no ?v=, which serves whatever stemcell is newest.
sub _pinned_stemcells {
	my ($self) = @_;
	my $env = $self->env;
	my (@pins, @loose, @unresolved, %seen);

	my $declared = $env->manifest_lookup('stemcells', []);
	for my $stemcell (ref($declared) eq 'ARRAY' ? @$declared : ()) {
		next unless ref($stemcell) eq 'HASH';
		my $os = $stemcell->{os} // _os_of($stemcell->{name}) // $stemcell->{name} // 'a stemcell';
		my $version = $stemcell->{version};
		if (defined $version && !ref($version) && $version =~ /^\d+(?:\.\d+)*$/) {
			push @pins, {os => $os, version => "$version", source => "set in the manifest's stemcells block"}
				unless $seen{"$os\@$version"}++;
		} else {
			push @loose, {os => $os, label => sprintf("%s at %s", $os,
				defined $version && !ref($version) && length($version) ? "'$version'" : 'no version')};
		}
	}

	my $pools = $env->manifest_lookup('resource_pools', []);
	for my $pool (ref($pools) eq 'ARRAY' ? @$pools : ()) {
		my $stemcell = ref($pool) eq 'HASH' ? $pool->{stemcell} : undef;
		next unless ref($stemcell) eq 'HASH';
		my $raw = $stemcell->{url};
		next unless defined $raw && !ref($raw) && length($raw);
		my $url  = $self->_bosh_variable($raw);
		my $sha1 = $self->_bosh_variable($stemcell->{sha1});
		unless (defined $url && !ref($url) && length($url) && $url !~ /\(\(/) {
			push @unresolved, $raw unless $seen{"\0$raw"}++;
			next;
		}
		next if $seen{$url}++;
		if (_unversioned_bosh_io_url($url)) {
			push @loose, {os => _os_of($url), label => sprintf("%s from bosh.io, whose URL names no version",
				$url =~ m{/(bosh-[^/?#]+)} ? $1 : $url)};
			next;
		}
		push @pins, {
			url    => $url,
			((defined $sha1 && !ref($sha1) && length($sha1) && $sha1 !~ /\(\(/) ? (sha1 => $sha1) : ()),
			_parse_stemcell_url($url),
			source => 'the stemcell the director itself runs',
		};
	}
	return (\@pins, \@loose, \@unresolved);
}

# }}}
# _bosh_variable - Resolve a ((name)) reference from the manifest's bosh-variables {{{
#
# Always returns one value.  manifest_lookup returns the key it found
# alongside the value in list context, so the lookup is forced to scalar
# context, or a caller that maps over several references would read the
# key name as the next value.
sub _bosh_variable {
	my ($self, $value) = @_;
	return $value unless defined $value && !ref($value)
		&& $value =~ /^\(\(\s*([^()\s]+)\s*\)\)$/;
	return scalar $self->env->manifest_lookup("bosh-variables.$1", undef);
}

# }}}
# _os_of - The stemcell os a stemcell name or file name carries {{{
sub _os_of {
	my ($name) = @_;
	return undef unless defined $name && !ref($name);
	return $name =~ /(ubuntu-[a-z]+|windows\d+[a-z0-9]*)/ ? $1 : undef;
}

# }}}
# _parse_stemcell_url - The name, os, and version a stemcell URL carries {{{
#
# Reads the shapes stemcells are published and saved under:
#
#   [light-]bosh-stemcell-<version>-<infrastructure>-<os>[-<suffix>].tgz,
#     where the suffix is go_agent, or a variant such as raw or rosetta
#   stemcell-bosh-<infrastructure>-<os>[-go_agent]-<version>.tgz, the name
#     a downloaded stemcell is often saved under
#   a bosh.io download, .../stemcells/<name>?v=<version>
#
# The name is returned only where the URL gives it for certain, since it is
# passed to bosh upload-stemcell, which skips the upload when the director
# has a stemcell by that name and version.  The file name of a variant
# doesn't settle the name of the stemcell inside it, so for a variant the
# name is left out.  Returns an empty list when the URL has none of these
# shapes.
sub _parse_stemcell_url {
	my ($url) = @_;
	my $os = qr/ubuntu-[a-z]+|windows\d+[a-z0-9]*/;
	my $tail = qr/\.tgz(?:[?#].*)?$/;
	if ($url =~ m{(?:^|/)(?:light-)?bosh-stemcell-(\d+(?:\.\d+)*)-(.+?)-($os)(?:-([a-z][a-z0-9_]*))?$tail}) {
		my ($version, $infra, $os, $suffix) = ($1, $2, $3, $4);
		return (version => $version, os => $os) if defined $suffix && $suffix ne 'go_agent';
		return (version => $version, os => $os, name => "bosh-$infra-$os".(defined $suffix ? "-$suffix" : ''));
	}
	if ($url =~ m{(?:^|/)stemcell-(bosh-.+?-($os)(?:-go_agent)?)-(\d+(?:\.\d+)*)$tail}) {
		return (version => $3, os => $2, name => $1);
	}
	if ($url =~ m{/(bosh-[^/?]+?-($os)(?:-go_agent)?)/?\?(?:[^#]*&)?v=(\d+(?:\.\d+)*)(?:[&#]|$)}) {
		return (version => $3, os => $2, name => $1);
	}
	return ();
}

# }}}
# _unversioned_bosh_io_url - Whether a URL is a bosh.io download of no exact version {{{
#
# bosh.io serves its newest stemcell for a download URL without ?v=, so
# such a URL pins nothing, like a version of 'latest'.
sub _unversioned_bosh_io_url {
	my ($url) = @_;
	return 0 unless $url =~ m{^https?://(?:www\.)?bosh\.io/d/};
	return $url !~ m{[?&]v=\d+(?:\.\d+)*(?:[&#]|$)};
}

# }}}
# _pin_label - How a pin is named in the output {{{
sub _pin_label {
	my ($pin) = @_;
	return "$pin->{os}\@$pin->{version}" if defined $pin->{os} && defined $pin->{version};
	return $pin->{url} // '?';
}

# }}}
# _upload_stemcell_url - Upload a pinned stemcell from its URL {{{
#
# Builds the command the way Service::BOSH::Stemcell::upload does.  A remote
# URL is fetched by the director, and its name and version let the director
# skip a stemcell it already holds.  A local path, or a file:// URL, is
# uploaded from where genesis runs.  Returns 1, and dies with the reason
# when the upload fails.
sub _upload_stemcell_url {
	my ($self, $bosh, $pin) = @_;
	my $url = $pin->{url};
	my @cmd = ('upload-stemcell');
	if ($url =~ m{^https?://}) {
		push @cmd, '--sha1', $pin->{sha1} if defined $pin->{sha1};
		push @cmd, '--version', $pin->{version}, '--name', $pin->{name}
			if defined $pin->{version} && defined $pin->{name};
	} else {
		$url =~ s{^file://}{};
	}
	my (undef, $rc) = $bosh->execute({output => 'reveal', interactive => 1}, @cmd, $url);
	die sprintf("bosh upload-stemcell failed (exit code %s); its output is above.\n", $rc) if $rc;
	return 1;
}

# }}}
# _upload_stemcell_version - Upload a pinned stemcell version from bosh.io {{{
#
# Looks the version up among the stemcells bosh.io lists for this IaaS and
# os.  When bosh.io does not list it, nothing is uploaded, because the
# newest stemcell is not a stand-in for a pinned one.  An empty list most
# likely means bosh.io's index is unavailable, so that is reported as such
# rather than as a wrong pin.  Returns 1, and dies with the reason, and the
# commands that get past it, when the upload fails.
sub _upload_stemcell_version {
	my ($self, $bosh, $pin, $type) = @_;
	my $env = $self->env;
	my $what = ($type ? "$type " : '').$pin->{os};
	my $by_hand = sprintf('%s upload-stemcell --sha1 <sha1> <url>', $self->_bosh_command);
	my @available = $bosh->available_stemcells(
		env  => $env,
		os   => $pin->{os},
		type => $type,
	);
	unless (@available) {
		die sprintf(
			"bosh.io listed no %s stemcells at all for this IaaS, so its index may be ".
			"unavailable%s, and version %s is not necessarily wrong.  No stemcell was ".
			"uploaded.  Retry once bosh.io lists stemcells again, or upload the stemcell ".
			"from another source with %s.\n",
			$what,
			$type ? ", or it publishes no $type stemcells for this IaaS (bosh-configs.stemcells.type is $type)" : '',
			$pin->{version}, $by_hand
		);
	}
	my ($stemcell) = grep {$_->{version} eq $pin->{version}} @available;
	unless ($stemcell) {
		die sprintf(
			"bosh.io lists no %s stemcell at version %s for this IaaS (the newest it ".
			"lists is %s), so no stemcell was uploaded.  Upload the stemcell from another ".
			"source with %s, or set params.stemcell_version to a version bosh.io lists ".
			"and run %s deploy.\n",
			$what, $pin->{version}, $available[0]{version},
			$by_hand, scalar $env->get_call_path_with_env
		);
	}
	die "bosh upload-stemcell failed; its output is above.\n"
		unless $stemcell->upload($bosh, dryrun => 0);
	return 1;
}

# }}}

1;
# vim: set ts=2 sw=2 sts=2 noet fdm=marker foldlevel=1:
