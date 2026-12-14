#!/usr/bin/env perl
# Unit tests for the +bloc-worker-credentials virtual feature in
# hooks/features.pm.
#
# The feature scopes the generated bloc worker secret in kit.yml
# (users/bloc-worker:password). Under ocfp the secret is always generated,
# because the ocfp feature always carries the bloc_worker UAA client. In a
# classic env it is generated only when the env turns on
# bloc-worker-integration, so an env that never asked for the client gets no
# new secret.
#
# spec/spec.t cannot cover the ocfp case: the ocfp path needs bloc config in
# vault and the validator sandbox provides none. So this file loads the real
# hook against thin doubles, the same way spec/unit/openbao-static-seal.t does.
#
# Required cases:
#   (a) ocfp turns on +bloc-worker-credentials.
#   (b) a classic env with bloc-worker-integration turns it on.
#   (c) a classic env without bloc-worker-integration leaves it off.
use strict;
use warnings;
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../..";
require "$root/hooks/features.pm";

{
	package Test::FeaturesEnv;
	sub new            { bless { name => $_[1] // 'test-bosh' }, $_[0] }
	sub name           { $_[0]{name} }
	sub use_create_env { 0 }

	package Test::FeaturesHook;
	our @ISA = ('Genesis::Hook::Features::BOSH');
	sub new {
		my ($class, %o) = @_;
		return bless {
			iaas         => $o{iaas},
			env          => Test::FeaturesEnv->new($o{name}),
			wanted       => [ @{ $o{features} } ],
			all_features => [],
			has_feature  => {},
		}, $class;
	}
	sub completed { 0 }
	sub iaas      { $_[0]{iaas} }
	sub env       { $_[0]{env} }
	sub features  { @{ $_[0]{wanted} } }
	# done hands back the features list that perform built, as an array ref.
	sub done      { $_[1] }
}

sub features_for {
	my (%o) = @_;
	my $list = Test::FeaturesHook->new(%o)->perform;
	return { map { ($_ => 1) } @$list };
}

subtest 'ocfp turns on the bloc worker credentials' => sub {
	my $f = features_for(iaas => 'gcp', features => [qw/ocfp/]);
	ok($f->{'+bloc-worker-credentials'}, '+bloc-worker-credentials is in the features list');
	ok($f->{'+doomsday-credentials'}, 'the doomsday credentials are still turned on');
};

subtest 'a classic env with bloc-worker-integration turns them on' => sub {
	my $f = features_for(iaas => 'vsphere', features => [qw/bloc-worker-integration/]);
	ok($f->{'+bloc-worker-credentials'}, '+bloc-worker-credentials is in the features list');
	ok($f->{'bloc-worker-integration'}, 'the feature itself is kept for the blueprint');
	ok(!$f->{'+doomsday-credentials'}, 'the doomsday credentials stay off');
};

subtest 'a classic env without bloc-worker-integration leaves them off' => sub {
	my $f = features_for(iaas => 'vsphere', features => [qw/doomsday-integration/]);
	ok(!$f->{'+bloc-worker-credentials'}, '+bloc-worker-credentials is not in the features list');
};

done_testing;
