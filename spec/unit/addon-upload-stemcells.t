#!/usr/bin/env perl
# Unit tests for the version arguments of hooks/addon-upload-stemcells~us.pm.
#
# The addon takes one or more [<os>@]<version> arguments.  The post-deploy
# stemcell step tells an operator to retry a failed pinned upload with
# `genesis <env> do upload-stemcells <os>@<version>`, so that form has to
# name the os it carries, and not the os with the @ still attached.
#
# Required cases:
#   (a) <os>@<version> yields that os and version.
#   (b) a bare version yields no os, so the addon's default os applies.
#   (c) 'latest' is accepted with or without an os.
#   (d) anything else is not a version.
#   (e) perform() uploads <os>@<version> for that os.
#   (f) a whole-number version, which the post-deploy step treats as a pin,
#       is a version here too, so the retry command it names is accepted.
use strict;
use warnings;
use FindBin;
use Test::More;

require "$FindBin::Bin/../../hooks/addon-upload-stemcells~us.pm";

my $parse = \&Genesis::Hook::Addon::BOSH::UploadStemcells::_parse_stemcell_arg;

subtest '(a) <os>@<version>' => sub {
	is_deeply([$parse->('ubuntu-noble@1.647')], ['ubuntu-noble', '1.647'], 'os and version');
	is_deeply([$parse->('ubuntu-jammy@1.1017')], ['ubuntu-jammy', '1.1017'], 'another os');
	is_deeply([$parse->('ubuntu-noble@1.647.2')], ['ubuntu-noble', '1.647.2'], 'a three-part version');
};

subtest '(b) a bare version' => sub {
	is_deeply([$parse->('1.647')], [undef, '1.647'], 'no os');
	is_deeply([$parse->('@1.647')], [undef, '1.647'], 'an empty os is no os');
};

subtest "(c) 'latest'" => sub {
	is_deeply([$parse->('latest')], [undef, 'latest'], 'bare');
	is_deeply([$parse->('ubuntu-noble@latest')], ['ubuntu-noble', 'latest'], 'with an os');
};

subtest '(d) not a version' => sub {
	is_deeply([$parse->($_)], [], "'$_' is not a version")
		for ('1x647', '1.', '1..647', 'stemcell.tgz', 'ubuntu-noble', '');
};

subtest '(f) a whole-number version' => sub {
	is_deeply([$parse->('3586')], [undef, '3586'], 'bare');
	is_deeply([$parse->('ubuntu-trusty@3586')], ['ubuntu-trusty', '3586'], 'with an os');

	# The post-deploy step's pin pattern and retry command, side by side.
	require "$FindBin::Bin/../../hooks/post-deploy.pm";
	for my $version ('3586', '1.647', '1.647.2') {
		my $retry = Genesis::Hook::PostDeploy::BOSH::_pin_retry_command(
			bless({env => Test::RetryEnv->new}, 'Genesis::Hook::PostDeploy::BOSH'),
			{os => 'ubuntu-noble', version => $version});
		my ($arg) = $retry =~ /upload-stemcells (\S+)$/;
		is_deeply([$parse->($arg // '')], ['ubuntu-noble', $version],
			"the step's retry for version $version is accepted");
	}
};

# --- perform() with test doubles ---------------------------------------

package Test::FakeStemcell;

sub new { my ($class, %o) = @_; return bless {%o, name => "bosh-test-$o{os}"}, $class }
sub description { return "Stemcell $_[0]{os}/$_[0]{version}" }
sub upload {
	my ($self, $bosh) = @_;
	push @{$bosh->{uploads}}, "$self->{os}\@$self->{version}";
	return 1;
}

package Test::FakeBosh;

sub new { return bless {uploads => [], asked => []}, shift }

sub available_stemcells {
	my ($self, %o) = @_;
	push @{$self->{asked}}, $o{os};
	my %versions = ('ubuntu-noble' => ['1.715', '1.647'], 'ubuntu-jammy' => ['1.1017']);
	my @list = map {Test::FakeStemcell->new(os => $o{os}, version => $_)} @{$versions{$o{os}} // []};
	return wantarray ? @list : \@list;
}

package Test::FakeEnv;

sub new { return bless {bosh => $_[1]}, $_[0] }
sub get_target_bosh { return $_[0]{bosh} }
sub stemcell_os     { return 'ubuntu-noble' }
sub lookup          { return undef }
sub iaas            { return 'openstack' }
sub notify          { return 1 }

package Test::RetryEnv;

sub new                    { return bless {}, shift }
sub get_call_path_with_env { return 'genesis test-env' }

package main;

subtest '(e) perform() uploads <os>@<version> for that os' => sub {
	my $bosh  = Test::FakeBosh->new;
	my $addon = bless {
		env  => Test::FakeEnv->new($bosh),
		args => ['ubuntu-jammy@1.1017', '1.647'],
	}, 'Genesis::Hook::Addon::BOSH::UploadStemcells';

	my $out = '';
	my $ok = do {
		local *STDERR;
		local *STDOUT;
		open(STDERR, '>', \$out);
		open(STDOUT, '>>', \$out);
		eval { $addon->perform; 1 };
	};
	ok($ok, 'perform() does not bail') or diag($@ =~ s/\e\[[0-9;]*m//gr);
	is_deeply([sort @{$bosh->{asked}}], ['ubuntu-jammy', 'ubuntu-noble'],
		'bosh.io is asked about each os by its name alone');
	is_deeply($bosh->{uploads}, ['ubuntu-jammy@1.1017', 'ubuntu-noble@1.647'],
		'each named version is uploaded');
};

done_testing;
