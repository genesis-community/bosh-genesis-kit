#!/usr/bin/env perl
# Unit tests for the feature loop in hooks/blueprint.pm.
#
# The blueprint checks the feature list twice. A pre-check accepts or rejects
# each feature against the valid list for the mode (ocfp or classic), and a
# later loop maps each accepted feature to its files and errors on any it does
# not recognize. A feature the pre-check accepts but the loop does not handle
# fails the whole blueprint, so every case here asserts that the blueprint
# completes and selects the files the feature promises.
#
# spec/spec.t cannot cover the ocfp cases: the ocfp path needs bloc config in
# vault and the validator sandbox provides none. So this file loads the real
# hook against thin doubles, the same way spec/ocfp-gcp.t does.
#
# Required cases:
#   (a) bosh-lb under ocfp adds ocfp/bosh-lb.yml once and the blueprint
#       completes.
use strict;
use warnings;
use FindBin;
use Test::More;

BEGIN {
	$INC{'Genesis.pm'} = 1;
	$INC{'Genesis/Hook/Blueprint.pm'} = 1;

	package Genesis;
	sub import {
		my $c = caller;
		no strict 'refs';
		*{"${c}::$_"} = \&{$_} for qw/bail info warning error in_array new_enough/;
	}
	sub bail    { die sprintf(shift, @_) . "\n" }
	sub error   { push @main::ERRORS, sprintf(shift, @_) }
	sub info    {}
	sub warning {}
	sub in_array {
		my ($x, @a) = @_;
		return scalar grep { defined($_) && !ref($_) && $_ eq $x } @a;
	}
	sub new_enough { 1 }

	package Genesis::Hook::Blueprint;
}

our @ERRORS;
my $KIT = "$FindBin::Bin/../..";
require "$KIT/hooks/blueprint.pm";

{
	package LocalEnv;
	sub ocfp_type      { $_[0]{type} }
	sub use_create_env { $_[0]{create_env} }
	sub lookup         { $_[2] }
	sub exodus_lookup  { '' }
	sub path           { '/nonexistent/ops/' . ($_[1] // '') }
	sub vault          { bless {}, 'LocalVault' }
	sub secrets_mount  { 'secret/' }
	sub secrets_base   { 'secret/test/bosh/' }
	sub exodus_mount   { 'secret/exodus/' }
	sub name           { 'test' }

	package LocalVault;
	sub has { 0 }

	package LocalBlueprint;
	our @ISA = ('Genesis::Hook::Blueprint::BOSH');
	sub iaas    { $_[0]{iaas} }
	sub is_ocfp { $_[0]{ocfp} }
	sub env     { bless { type => $_[0]{type}, create_env => $_[0]{create_env} }, 'LocalEnv' }
	sub features { @{ $_[0]{features} } }
	sub want_feature {
		my ($s, $f) = @_;
		return scalar grep { $_ eq $f } @{ $s->{features} };
	}
	sub set_features { my $s = shift; $s->{features} = [@_] }
	sub kit_has_file { -f "$KIT/$_[1]" }
	sub add_files    { my $s = shift; push @{ $s->{files} }, @_ }
	sub remove_files {
		my ($s, @remove) = @_;
		my %drop = map { ($_ => 1) } @remove;
		$s->{files} = [grep { !$drop{$_} } @{ $s->{files} }];
	}
	sub add_files_if_wants {
		my ($s, $f, @a) = @_;
		$s->add_files(@a) if $s->want_feature($f);
	}
	sub add_files_if_exists {
		my ($s, @a) = @_;
		$s->add_files(grep { $s->kit_has_file($_) } @a);
	}
	sub kit_bug           { die "$_[1]\n" }
	sub relative_env_path { 'test.yml' }
	sub done              { $_[0]{files} }
}

# Run the blueprint and hand back (files, failure). Exactly one is defined.
sub blueprint {
	my (%args) = @_;
	@ERRORS = ();
	my $hook = bless {
		iaas       => $args{iaas},
		type       => $args{type} // 'ocf',
		ocfp       => $args{ocfp} ? 1 : 0,
		create_env => $args{create_env} ? 1 : 0,
		features   => $args{features},
		files      => [],
	}, 'LocalBlueprint';
	my $files = eval { $hook->perform };
	return (undef, join("\n", @ERRORS, $@ // '')) unless $files;
	return ($files, undef);
}

sub count_of {
	my ($file, $files) = @_;
	return scalar grep { $_ eq $file } @$files;
}

subtest 'bosh-lb under ocfp attaches the bosh-lb VM extension' => sub {
	my ($files, $err) = blueprint(
		iaas => 'gcp', type => 'ocf', ocfp => 1,
		features => [qw/ocfp bosh-lb/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('ocfp/bosh-lb.yml', $files // []), 1,
		'ocfp/bosh-lb.yml is selected exactly once');
	ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
};

subtest 'bosh-lb in a classic director-deployed env attaches the VM extension' => sub {
	my ($files, $err) = blueprint(
		iaas => 'vsphere', features => [qw/bosh-lb/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('overlay/addons/bosh-lb.yml', $files // []), 1,
		'overlay/addons/bosh-lb.yml is selected exactly once');
	is(count_of('ocfp/bosh-lb.yml', $files // []), 0,
		'the ocfp file is not selected');
	ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
};

subtest 'bosh-lb in a classic create-env env is refused' => sub {
	my ($files, $err) = blueprint(
		iaas => 'vsphere', create_env => 1, features => [qw/bosh-lb/],
	);
	ok(!defined $files, 'the blueprint stops');
	like($err // '', qr/bosh-lb.*cloud config/is,
		'the error says the VM extension comes from cloud config');
};

subtest 'trust-parent-bosh in a classic director-deployed env trusts the parent CA' => sub {
	my ($files, $err) = blueprint(
		iaas => 'vsphere', features => [qw/trust-parent-bosh/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('overlay/addons/trust-parent-bosh.yml', $files // []), 1,
		'overlay/addons/trust-parent-bosh.yml is selected exactly once');
	ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
};

subtest 'trust-parent-bosh in a classic create-env env is refused' => sub {
	my ($files, $err) = blueprint(
		iaas => 'vsphere', create_env => 1, features => [qw/trust-parent-bosh/],
	);
	ok(!defined $files, 'the blueprint stops');
	like($err // '', qr/trust-parent-bosh.*create-env BOSH has no parent/is,
		'the error says a create-env BOSH has no parent director');
};

subtest 'trust-parent-bosh under ocfp is folded into the ocfp feature' => sub {
	my ($files, $err) = blueprint(
		iaas => 'gcp', type => 'ocf', ocfp => 1,
		features => [qw/ocfp trust-parent-bosh/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('ocfp/trust-parent-bosh.yml', $files // []), 1,
		'ocfp/trust-parent-bosh.yml is selected exactly once');
	is(count_of('overlay/addons/trust-parent-bosh.yml', $files // []), 0,
		'the classic overlay is not selected');
};

subtest 'trust-bosh in a classic env trusts the director CA' => sub {
	for my $create_env (0, 1) {
		my ($files, $err) = blueprint(
			iaas => 'vsphere', create_env => $create_env, features => [qw/trust-bosh/],
		);
		ok(defined $files, "the blueprint completes (create_env=$create_env)") or diag($err);
		is(count_of('overlay/addons/trust-bosh.yml', $files // []), 1,
			'overlay/addons/trust-bosh.yml is selected exactly once');
		is(count_of('overlay/addons/trust-bosh-and-parent.yml', $files // []), 0,
			'the combined overlay is not selected');
		ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
	}
};

subtest 'trust-bosh with trust-parent-bosh builds one bundle' => sub {
	for my $order ([qw/trust-bosh trust-parent-bosh/], [qw/trust-parent-bosh trust-bosh/]) {
		my ($files, $err) = blueprint(iaas => 'vsphere', features => $order);
		ok(defined $files, "the blueprint completes (@$order)") or diag($err);
		my @f = @{ $files // [] };
		is(count_of('overlay/addons/trust-bosh-and-parent.yml', \@f), 1,
			'the combined overlay is selected exactly once');
		my ($last) = grep { $f[$_] eq 'overlay/addons/trust-bosh-and-parent.yml' } 0..$#f;
		my ($a)    = grep { $f[$_] eq 'overlay/addons/trust-bosh.yml' } 0..$#f;
		my ($b)    = grep { $f[$_] eq 'overlay/addons/trust-parent-bosh.yml' } 0..$#f;
		ok(defined $last && defined $a && defined $b && $last > $a && $last > $b,
			'the combined overlay loads after both single overlays');
		ok(-f "$KIT/$_", "selected file exists: $_") for @f;
	}
};

subtest 'trust-bosh under ocfp is folded into the ocfp feature' => sub {
	my ($files, $err) = blueprint(
		iaas => 'gcp', type => 'ocf', ocfp => 1,
		features => [qw/ocfp trust-bosh/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('overlay/addons/trust-bosh.yml', $files // []), 0,
		'the classic overlay is not selected');
};

subtest 'ocfp carries the bloc worker UAA client' => sub {
	my ($files, $err) = blueprint(
		iaas => 'gcp', type => 'ocf', ocfp => 1,
		features => [qw/ocfp/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('overlay/addons/bloc-worker-integration.yml', $files // []), 1,
		'the bloc-worker-integration overlay is selected exactly once');
	ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
};

subtest 'bloc-worker-integration under ocfp is folded into the ocfp feature' => sub {
	my ($files, $err) = blueprint(
		iaas => 'gcp', type => 'ocf', ocfp => 1,
		features => [qw/ocfp bloc-worker-integration/],
	);
	ok(defined $files, 'the blueprint completes') or diag($err);
	is(count_of('overlay/addons/bloc-worker-integration.yml', $files // []), 1,
		'the overlay is still selected exactly once');
};

subtest 'bloc-worker-integration in a classic env adds the UAA client' => sub {
	my ($files, $err) = blueprint(
		iaas => 'vsphere',
		features => [qw/bloc-worker-integration +bloc-worker-credentials/],
	);
	ok(defined $files, 'the blueprint completes, and the credentials feature is a no-op') or diag($err);
	is(count_of('overlay/addons/bloc-worker-integration.yml', $files // []), 1,
		'the bloc-worker-integration overlay is selected exactly once');
	ok(-f "$KIT/$_", "selected file exists: $_") for @{ $files // [] };
};

done_testing;
