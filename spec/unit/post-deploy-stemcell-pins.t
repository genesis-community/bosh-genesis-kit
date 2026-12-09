#!/usr/bin/env perl
# Unit tests for the post-deploy stemcell step in hooks/post-deploy.pm.
#
# Two defects let a director end up with a stemcell no deployment could
# use.  The stemcell step ran even when the cpi-config step before it had
# failed, and it uploaded the newest stemcell bosh.io lists rather than the
# version the environment pins.  A stemcell uploaded while the director has
# no CPI config is registered for the default CPI only, so once the CPI
# config lands, a deployment that names a CPI cannot use it, and a later
# deploy that asks for 'latest' resolves to that stemcell and fails its
# stemcell check.
#
# Required cases:
#   (a) a failed cpi-config step blocks the stemcell step, and the operator
#       is told which step blocked it and why that matters.
#   (b) a cpi-config step that was itself skipped blocks it the same way.
#   (c) a version pinned in the manifest's stemcells block is uploaded
#       exactly, never the newest bosh.io lists.
#   (d) the director's own stemcell on a create-env manifest is a pin, and
#       its URL and sha1 are uploaded as they are.
#   (e) a pinned version that is already on the director for every CPI is
#       not uploaded again, and one missing from a CPI is.
#   (f) a pinned version bosh.io does not list fails the step and uploads
#       nothing in its place.
#   (g) an environment that pins nothing keeps the previous behavior and
#       says so.
#   (h) a version of 'latest' is not a pin, and the output says so.
#   (i) a blocked stemcell step is retried with a deploy, never with the
#       upload-stemcells addon, which has no cpi-config guard and can
#       upload the newest stemcell.
#   (j) a failed pinned upload names the exact command that retries it,
#       and the summary carries that command.
#   (k) on a director with named CPIs, a stemcell registered for the
#       default CPI only, or for some of the CPIs, is flagged with the
#       command that re-uploads it, which registers it for every CPI.
#       Deleting it is offered only for one registered for the default CPI
#       alone, when another stemcell of its os is on every CPI, and nothing
#       is deleted.
#   (l) without a pin, only a stemcell registered for every CPI counts as
#       present, so a director that holds only stranded stemcells gets the
#       newest one bosh.io lists, and that one is not flagged.
#   (m) the os and version are read from every stemcell URL and file name
#       shape, including suffixes after the os such as -raw.
#   (n) a URL the step cannot read, a file:// URL, and a local path are
#       uploaded as they are.
#   (o) a bosh.io URL with no ?v= pins no version, and the output says so.
#   (p) interactively, the operator is asked before an upload, and
#       declining is not a failure.
#   (q) a version of '1.latest' is not a pin.
#   (r) every pin is tried even when one fails, whether bosh.io is
#       unreachable or the upload fails, and every failure is reported at
#       the end with its retry command.
#   (s) a version bosh.io does not list is reported with the commands that
#       get past it, and an empty bosh.io list is reported as a likely
#       outage rather than a wrong pin.
#   (t) a pin whose os differs from bosh-configs.stemcells.os is flagged.
#   (u) the stemcells some CPIs lack are checked after the uploads, and no
#       stemcell the step uploads, or tries to upload, is flagged for
#       deletion, even when the step cannot read its name.
#   (v) while the environment pins a version, nothing the step or the hook
#       prints points at the upload-stemcells addon without a version, which
#       offers the newest stemcell first: not a step that dies before it
#       uploads, not the usage text, and not an os that pins no version.
#   (w) a stemcell URL whose ((variable)) the manifest's bosh-variables
#       don't resolve is reported as such, and the newest stemcell is not
#       uploaded in its place.
#   (x) bosh-configs.stemcells.type is passed to bosh.io, the director's
#       CPIs are read afresh rather than from a cache made before the cpi
#       config, and a ((variable)) lookup yields one value in list context.
use strict;
use warnings;
use FindBin;
use Test::More;

my $kit_dir = "$FindBin::Bin/../..";
require "$kit_dir/hooks/post-deploy.pm";

# --- Test doubles ------------------------------------------------------

package Test::FakeStemcell;

sub new { my ($class, %o) = @_; return bless {%o}, $class }

sub upload {
	my ($self, $bosh, %opts) = @_;
	my $id = "$self->{os}\@$self->{version}";
	push @{$bosh->{uploads}}, $id;
	return 0 if $bosh->{rc} || $bosh->{fail_uploads}{$id};
	$bosh->register($id);
	return 1;
}

package Test::FakeBosh;

# stemcells mirrors Service::BOSH::Director::stemcells: a hash keyed by
# os@version whose entries list the CPIs each stemcell is registered for.
# A successful upload registers the stemcell for every CPI, as a director
# does, so a read after the upload sees it.  url_ids names the os@version
# of a URL whose name the step cannot read.
sub new {
	my ($class, %o) = @_;
	return bless {
		url_ids     => $o{url_ids} // {},
		stale_cpis  => $o{stale_cpis},
		types       => [],
		stemcells_die => $o{stemcells_die},
		on_director => $o{on_director} // {},
		cpis        => $o{cpis} // [],
		bosh_io     => $o{bosh_io} // [],
		rc          => $o{rc} // 0,
		fail_uploads => {map {($_ => 1)} @{$o{fail_uploads} // []}},
		uploads     => [],
		executed    => [],
		listed      => 0,
	}, $class;
}

sub stemcells {
	my ($self) = @_;
	die "Could not reach the BOSH director\n" if $self->{stemcells_die};
	my %h = map {
		my ($os, $v) = split /@/, $_;
		($_ => {id => $_, os => $os, version => $v, cpis => $self->{on_director}{$_},
			names => {"bosh-openstack-kvm-$os" => $self->{on_director}{$_}}})
	} keys %{$self->{on_director}};
	return wantarray ? %h : \%h;
}

# stale_cpis stands for the CPI list a director cached before the cpi
# config was uploaded, which only a refresh replaces.
sub cpis {
	my ($self, %opts) = @_;
	return @{(!$opts{refresh} && $self->{stale_cpis}) || $self->{cpis}};
}

sub register {
	my ($self, $id) = @_;
	my $has = $self->{on_director}{$id} //= [];
	my %has = map {($_ => 1)} @$has;
	push @$has, grep {!$has{$_}} (@{$self->{cpis}} ? @{$self->{cpis}} : ('<default>'));
	return;
}

# bosh_io is the list of noble versions bosh.io serves, or a hash of such
# lists by os, where 'unreachable' stands for bosh.io not answering, which
# Genesis reports by bailing.
sub available_stemcells {
	my ($self, %opts) = @_;
	$self->{listed}++;
	push @{$self->{types}}, $opts{type};
	my $os = $opts{os} // 'ubuntu-noble';
	my $versions = ref($self->{bosh_io}) eq 'HASH'
		? $self->{bosh_io}{$os} // []
		: ($os eq 'ubuntu-noble' ? $self->{bosh_io} : []);
	die "Unable to reach bosh.io to list stemcells for $os (HTTP status: none).\n"
		if !ref($versions) && $versions eq 'unreachable';
	my @list = map {
		Test::FakeStemcell->new(os => $os, version => $_, type => 'regular')
	} @$versions;
	return wantarray ? @list : \@list;
}

sub execute {
	my ($self, @cmd) = @_;
	shift @cmd if ref($cmd[0]) eq 'HASH';
	push @{$self->{executed}}, [@cmd];
	if (!$self->{rc} && ($cmd[0] // '') eq 'upload-stemcell') {
		my %opt = map {($cmd[$_] => $cmd[$_ + 1])} grep {$cmd[$_] =~ /^--(?:name|version)$/} 0..$#cmd - 1;
		my $id = $self->{url_ids}{$cmd[-1]}
			// ((defined $opt{'--name'} && $opt{'--name'} =~ /(ubuntu-[a-z]+)/ && defined $opt{'--version'})
				? "$1\@$opt{'--version'}" : undef);
		$self->register($id) if defined $id;
	}
	return (undef, $self->{rc});
}

package Test::FakeEnv;

sub new {
	my ($class, %o) = @_;
	return bless {
		manifest   => $o{manifest} // {},
		params     => $o{params} // {},
		bosh       => $o{bosh},
		create_env => $o{create_env} // 0,
	}, $class;
}

sub _dig {
	my ($data, $key, $default) = @_;
	for my $part (split /\./, $key) {
		return $default unless ref($data) eq 'HASH' && exists $data->{$part};
		$data = $data->{$part};
	}
	return $data;
}

# Genesis' manifest_lookup and lookup return struct_lookup's result, which
# is ($value, $key) in list context, so these do the same.  A caller that
# uses one in list context, such as inside a map, gets the key name too.
sub manifest_lookup {
	my ($s, $k, $d) = @_;
	my $v = _dig($s->{manifest}, $k, $d);
	return wantarray ? ($v, $k) : $v;
}
sub lookup {
	my ($s, $k, $d) = @_;
	my $v = _dig($s->{params}, $k, $d);
	return wantarray ? ($v, $k) : $v;
}
sub get_target_bosh        { return $_[0]{bosh} }
sub notify                 { return 1 }
sub iaas                   { return 'pve' }
sub use_create_env         { return $_[0]{create_env} }
sub get_call_path_with_env { return 'genesis test-env' }
sub has_feature            { return 0 }
sub name                   { return 'test-env' }

package Test::StemcellHook;

our @ISA = ('Genesis::Hook::PostDeploy::BOSH');

# upload_stemcells runs for real.  The base class's own upload_stemcells,
# which uploads the newest stemcell bosh.io lists, is stubbed below so a
# test can tell whether the kit fell back to it.
sub new {
	my ($class, %o) = @_;
	return bless {env => $o{env}, rc => 0}, $class;
}

package Test::StepsHook;

our @ISA = ('Genesis::Hook::PostDeploy::BOSH');

# Every step method is scripted, so perform() drives the kit's real step
# list and runner without touching a director.
sub new {
	my ($class, %o) = @_;
	return bless {
		env      => Test::FakeEnv->new(manifest => $o{manifest}),
		rc       => 0,
		outcomes => $o{outcomes} // {},
		called   => [],
	}, $class;
}

sub _step {
	my ($self, $name) = @_;
	push @{$self->{called}}, $name;
	return exists $self->{outcomes}{$name} ? $self->{outcomes}{$name} : 1;
}

sub upload_director_cpi_config     { return $_[0]->_step('cpi_config') }
sub update_director_network_config { return $_[0]->_step('network_config') }
sub upload_runtime_config_releases { return $_[0]->_step('runtime_releases') }
sub _upload_dns_runtime_config     { return $_[0]->_step('dns_runtime_config') }
sub upload_stemcells               { return $_[0]->_step('stemcells') }
sub step_before_cpi                { return $_[0]->_step('before_cpi') }

package Test::RetryHook;

our @ISA = ('Test::StepsHook');

# The stemcell step fails and names the commands that retry it.
sub new {
	my ($class, %o) = @_;
	my $self = Test::StepsHook::new($class);
	$self->{retries} = $o{retries};
	return $self;
}

sub upload_stemcells {
	my ($self) = @_;
	$self->_step('stemcells');
	$self->{step_retries} = [@{$self->{retries}}];
	return 0;
}

package main;

my $fell_back = 0;
{
	no warnings qw(redefine once);
	*Genesis::Hook::PostDeploy::upload_stemcells = sub { $fell_back++; return 1 };
}

# capture runs a block with STDOUT and STDERR captured, so Genesis' output
# can be checked and stays out of the TAP stream.
sub capture {
	my ($code) = @_;
	my $captured = '';
	open(my $save_out, '>&', \*STDOUT) or die "cannot dup STDOUT: $!";
	open(my $save_err, '>&', \*STDERR) or die "cannot dup STDERR: $!";
	close(STDOUT);
	close(STDERR);
	open(STDOUT, '>',  \$captured) or die "cannot capture STDOUT: $!";
	open(STDERR, '>>', \$captured) or die "cannot capture STDERR: $!";
	my $result = eval { $code->() };
	my $err = $@;
	close(STDOUT);
	close(STDERR);
	open(STDOUT, '>&', $save_out) or die "cannot restore STDOUT: $!";
	open(STDERR, '>&', $save_err) or die "cannot restore STDERR: $!";
	die $err if $err;
	return ($result, $captured =~ s/\e\[[0-9;]*m//gr);
}

# flat joins the output into one line, since Genesis wraps long lines and
# a command can be split across two of them.
sub flat { return $_[0] =~ s/\s+/ /gr }

sub stemcell_hook {
	my (%o) = @_;
	my $bosh = Test::FakeBosh->new(%{$o{bosh} // {}});
	my $env  = Test::FakeEnv->new(manifest => $o{manifest}, params => $o{params}, bosh => $bosh,
		create_env => $o{create_env});
	return (Test::StemcellHook->new(env => $env), $bosh);
}

my $DIRECTOR_DEPLOYED = {
	stemcells => [{alias => 'default', os => 'ubuntu-noble', version => '1.647'}],
};

my $PVE_URL = 'https://storage.googleapis.com/bosh-core-stemcells/1.647/bosh-stemcell-1.647-openstack-kvm-ubuntu-noble.tgz';
my $PVE_SHA1 = '0123456789abcdef0123456789abcdef01234567';
my $CREATE_ENV = {
	resource_pools => [{name => 'vms', stemcell => {url => '((stemcell_url))', sha1 => '((stemcell_sha1))'}}],
	'bosh-variables' => {stemcell_url => $PVE_URL, stemcell_sha1 => $PVE_SHA1},
};

subtest '(a) a failed cpi-config step blocks the stemcell upload' => sub {
	my $hook = Test::StepsHook->new(outcomes => {cpi_config => 0});
	my ($result, $out) = capture(sub { $hook->perform });

	ok(!(grep {$_ eq 'stemcells'} @{$hook->{called}}), 'the stemcell step does not run');
	ok((grep {$_ eq 'network_config'} @{$hook->{called}}), 'steps that do not need the cpi config still run');
	ok(defined($result) && !$result, 'the hook reports failure');
	like($out, qr/stemcell upload.*blocked by cpi-config upload/s, 'the skip names the step that blocked it');
	like($out, qr/default CPI/, 'the operator is told why the stemcell has to wait for the cpi config');
	like(flat($out), qr/stemcell upload - not run \(blocked by cpi-config upload\); once fixed, genesis test-env deploy/,
		'the skip names how to finish the step');
};

subtest '(b) a skipped cpi-config step blocks the stemcell upload too' => sub {
	my @steps = Genesis::Hook::PostDeploy::BOSH->_post_deploy_steps;
	my ($cpi)   = grep {$_->{id} eq 'cpi-config'} @steps;
	my ($stems) = grep {$_->{id} eq 'stemcells'}  @steps;
	is(($stems->{needs} // {})->{'cpi-config'}, 'skip', 'the stemcell step needs the cpi-config step');

	# A step ahead of cpi-config fails and blocks it, so cpi-config is
	# skipped rather than failed; the kit's real stemcell step follows.
	my $hook = Test::StepsHook->new(outcomes => {before_cpi => 0});
	my ($report, $out) = capture(sub {
		$hook->_run_post_deploy_steps(
			{id => 'before-cpi', label => 'before', method => 'step_before_cpi', retry => '%s x'},
			{%$cpi, needs => {'before-cpi' => 'skip'}},
			$stems,
		);
	});
	is_deeply($hook->{called}, ['before_cpi'], 'neither cpi-config nor the stemcell step runs');
	is_deeply([map {$_->{id}} @{$report->{skipped}}], ['cpi-config', 'stemcells'],
		'both are reported as skipped');
	is($report->{skipped}[1]{because}, 'cpi-config', 'the stemcell skip names cpi-config');
	like($out, qr/stemcell upload/, 'the skip is announced when it happens');
};

subtest '(c) a pinned version is uploaded exactly' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.715', '1.700', '1.647']},
	);
	$fell_back = 0;
	my ($result, $out) = capture(sub { $hook->upload_stemcells });

	ok($result, 'the step succeeds');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'only the pinned version is uploaded');
	is($fell_back, 0, 'the newest-from-bosh.io path is not used');
	like($out, qr/1\.647/, 'the output names the pinned version');
};

subtest '(d) a create-env director uploads its own pinned stemcell URL' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $CREATE_ENV,
		bosh     => {bosh_io => ['1.715']},
	);
	$fell_back = 0;
	my ($result) = capture(sub { $hook->upload_stemcells });

	ok($result, 'the step succeeds');
	is($bosh->{listed}, 0, 'bosh.io is not consulted');
	is_deeply($bosh->{executed}, [[
		'upload-stemcell',
		'--sha1', $PVE_SHA1,
		'--version', '1.647',
		'--name', 'bosh-openstack-kvm-ubuntu-noble',
		$PVE_URL,
	]], 'the pinned URL and sha1 are uploaded, with the name and version they carry');
	is($fell_back, 0, 'the newest-from-bosh.io path is not used');

	my ($bhook, $bbosh) = stemcell_hook(manifest => {
		resource_pools => [{stemcell => {url => 'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble?v=1.562'}}],
	});
	capture(sub { $bhook->upload_stemcells });
	is_deeply($bbosh->{executed}[0], [
		'upload-stemcell', '--version', '1.562', '--name', 'bosh-openstack-kvm-ubuntu-noble',
		'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble?v=1.562',
	], 'a bosh.io download URL yields its name and version too');
};

subtest '(e) a pinned version already on the director' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.647'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.647' => ['z1', 'z2'], 'ubuntu-noble@1.715' => ['<default>']}},
	);
	my ($result) = capture(sub { $hook->upload_stemcells });
	ok($result, 'the step succeeds');
	is_deeply($bosh->{uploads}, [], 'nothing is uploaded when every CPI has it');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.715', '1.647'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.647' => ['z1'], 'ubuntu-noble@1.715' => ['<default>']}},
	);
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'],
		'a pinned version missing from one CPI is uploaded, and another version on the director does not count');
};

subtest '(f) a pinned version bosh.io does not list fails the step' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.715', '1.700']},
	);
	$fell_back = 0;
	my ($result, $out) = capture(sub { $hook->upload_stemcells });

	ok(defined($result) && !$result, 'the step fails');
	is_deeply($bosh->{uploads}, [], 'no other version is uploaded in its place');
	is($fell_back, 0, 'the newest-from-bosh.io path is not used');
	like($out, qr/1\.647/, 'the error names the pinned version');
};

subtest '(g) an environment that pins nothing gets the newest stemcell' => sub {
	my ($hook, $bosh) = stemcell_hook(manifest => {}, bosh => {bosh_io => ['1.715', '1.647']});
	$fell_back = 0;
	my ($result, $out) = capture(sub { $hook->upload_stemcells });

	ok($result, 'the step succeeds');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.715'], 'the newest stemcell bosh.io lists is uploaded');
	is($fell_back, 0, "Genesis' own upload_stemcells, which counts any stemcell as present, is not used");
	like($out, qr/pins no stemcell version/, 'the output says no version is pinned');
	like($out, qr/newest/, 'the output says the newest stemcell is used instead');
};

subtest "(h) a version of 'latest' is not a pin" => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => {stemcells => [{alias => 'default', os => 'ubuntu-noble', version => 'latest'}]},
		bosh     => {bosh_io => ['1.715', '1.647']},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });

	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.715'], 'the newest stemcell is uploaded');
	like($out, qr/pins no stemcell version/, 'the output says no version is pinned');
	like($out, qr/ubuntu-noble.*'latest'/, "the output names the os and its 'latest' version");

	($hook, $bosh) = stemcell_hook(
		manifest => {stemcells => [
			{alias => 'default', os => 'ubuntu-noble', version => '1.647'},
			{alias => 'jammy',   os => 'ubuntu-jammy', version => 'latest'},
		]},
		bosh => {bosh_io => ['1.715', '1.647']},
	);
	$fell_back = 0;
	($result, $out) = capture(sub { $hook->upload_stemcells });
	is($fell_back, 0, "Genesis' own upload_stemcells is not used");
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'only the pinned os is uploaded');
	like($out, qr/ubuntu-jammy/, 'the os without a pin is named in the output');
	like(flat($out), qr/genesis test-env do upload-stemcells ubuntu-jammy\@<version>/,
		'and the command that uploads it asks for a version of that os');
	unlike(flat($out), qr/do upload-stemcells(?! ubuntu-)/, 'and never for the newest stemcell');
};

subtest '(i) a blocked stemcell step is retried with a deploy' => sub {
	my $hook = Test::StepsHook->new(outcomes => {cpi_config => 0});
	my ($result, $out) = capture(sub { $hook->perform });

	like(flat($out), qr/stemcell upload - not run.*?once fixed, genesis test-env deploy\b/,
		'the retry is a deploy, which uploads the cpi config before the stemcell');
	unlike($out, qr/upload-stemcells/,
		'the upload-stemcells addon is not suggested anywhere, since it would upload without the cpi config');
};

subtest '(j) a failed pinned upload names the exact retry command' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.715', '1.647'], rc => 1},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'the step fails');
	like(flat($out), qr/genesis test-env do upload-stemcells ubuntu-noble\@1\.647/,
		'a version pin is retried with the addon and that exact version');
	is_deeply($hook->{step_retries}, ['genesis test-env do upload-stemcells ubuntu-noble@1.647'],
		'the step hands the exact command to the summary');

	($hook, $bosh) = stemcell_hook(manifest => $CREATE_ENV, create_env => 1, bosh => {rc => 1});
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'a URL upload that returns non-zero fails the step');
	my $cmd = "genesis test-env bosh upload-stemcell --sha1 $PVE_SHA1 $PVE_URL";
	like(flat($out), qr/\Q$cmd\E/, 'a URL pin is retried with its URL and sha1');
	is_deeply($hook->{step_retries}, [$cmd], 'the step hands that command to the summary');

	($hook, $bosh) = stemcell_hook(manifest => $CREATE_ENV, bosh => {rc => 1});
	capture(sub { $hook->upload_stemcells });
	like($hook->{step_retries}[0], qr/^genesis test-env bosh --self upload-stemcell /,
		'a director deployed by another director is targeted with --self');

	# A URL with ? or & would glob in zsh or background the command, and a
	# path with a space would split, so the retry command quotes them.
	my %quoted = (
		'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble?v=1.647&foo=1'
			=> q{'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble?v=1.647&foo=1'},
		'/home/ubuntu/my stemcells/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz'
			=> q{'/home/ubuntu/my stemcells/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz'},
		"https://x.example/it's/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz"
			=> q{'https://x.example/it'\''s/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz'},
	);
	for my $url (sort keys %quoted) {
		($hook, $bosh) = stemcell_hook(manifest => {resource_pools => [{stemcell => {url => $url}}]},
			create_env => 1, bosh => {rc => 1});
		capture(sub { $hook->upload_stemcells });
		is($hook->{step_retries}[0], "genesis test-env bosh upload-stemcell $quoted{$url}",
			"the retry command quotes $url for the shell");
	}

	my $steps = Test::RetryHook->new(retries => [$cmd]);
	($result, $out) = capture(sub { $steps->perform });
	like(flat($out), qr/stemcell upload - retry with \Q$cmd\E/,
		'the summary gives the command the step named');
	unlike($out, qr/retry with\s+genesis test-env do upload-stemcells\s*$/m,
		'and not the generic addon retry');
};

subtest '(k) stemcells some CPIs cannot use are flagged' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.715', '1.647'], cpis => ['z1', 'z2'], on_director => {
			'ubuntu-noble@1.647' => ['z1', 'z2'],
			'ubuntu-noble@1.715' => ['<default>'],
			'ubuntu-noble@1.700' => ['z1'],
			'ubuntu-noble@1.690' => ['<default>', 'z1', 'z2'],
		}},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	my $flat = flat($out);

	ok($result, 'the step still succeeds');
	like($flat, qr{holds stemcell bosh-openstack-kvm-ubuntu-noble/1\.715 for the default CPI only.*?re-upload it.*?genesis test-env do upload-stemcells ubuntu-noble\@1\.715}i,
		'a stemcell registered for the default CPI only is flagged with the command that re-uploads it');
	like($flat, qr{genesis test-env bosh --self delete-stemcell bosh-openstack-kvm-ubuntu-noble/1\.715},
		'and, since other noble stemcells are on every CPI, with the command that deletes it');
	like($flat, qr{holds stemcell bosh-openstack-kvm-ubuntu-noble/1\.700 for CPI z1 only.*?genesis test-env do upload-stemcells ubuntu-noble\@1\.700},
		'a stemcell registered for some of the CPIs is flagged with the command that re-uploads it');
	unlike($flat, qr{delete-stemcell \S+/1\.700\b},
		'but not with the command that deletes it, since a deployment on its CPI can use it');
	like($flat, qr{1\.700\b.*?\bz2\b}, 'the CPI it is missing from is named');
	unlike($flat, qr{(?:delete-stemcell \S+|holds stemcell \S+)/1\.(?:647|690)\b},
		'a stemcell registered for every CPI is not flagged');
	is_deeply([grep {$_->[0] eq 'delete-stemcell'} @{$bosh->{executed}}], [], 'nothing is deleted');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.647'], cpis => ['z1', 'z2'], on_director => {
			'ubuntu-noble@1.647' => ['z1', 'z2'],
			'ubuntu-jammy@1.400' => ['<default>'],
		}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	$flat = flat($out);
	like($flat, qr{do upload-stemcells ubuntu-jammy\@1\.400}, 'a default-only stemcell of another os is flagged');
	unlike($flat, qr/delete-stemcell/,
		'but deleting it is not offered, since no other stemcell of its os is on every CPI');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.647'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.647' => ['<default>']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'a pin registered for the default CPI only is uploaded');
	unlike($out, qr/delete-stemcell/, 'and is not flagged, since the upload registers it for every CPI');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {on_director => {'ubuntu-noble@1.647' => ['<default>'], 'ubuntu-noble@1.715' => ['<default>']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	unlike($out, qr/delete-stemcell/, 'a director with no named CPIs has nothing to flag');

	($hook, $bosh) = stemcell_hook(
		manifest   => $CREATE_ENV,
		create_env => 1,
		bosh       => {cpis => ['z1'], on_director => {'ubuntu-noble@1.647' => ['z1'], 'ubuntu-noble@1.715' => ['<default>']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	like(flat($out), qr{genesis test-env bosh delete-stemcell bosh-openstack-kvm-ubuntu-noble/1\.715},
		'a create-env director is targeted without --self');
};

subtest '(l) without a pin, only a stemcell on every CPI counts as present' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => {},
		bosh     => {bosh_io => ['1.715', '1.647'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.715' => ['<default>'], 'ubuntu-noble@1.700' => ['z1']}},
	);
	$fell_back = 0;
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	my $flat = flat($out);
	ok($result, 'the step succeeds');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.715'],
		'a director holding only stranded stemcells gets the newest one');
	is($fell_back, 0, "Genesis' own upload_stemcells is not used");
	unlike($flat, qr{holds stemcell \S+/1\.715\b}, 'the stemcell the step just re-uploaded to every CPI is not flagged');
	unlike($flat, qr{delete-stemcell}, 'and nothing is offered for deletion');
	like($flat, qr{uploading stemcell ubuntu-noble\@1\.715.*holds stemcell \S+/1\.700 for CPI z1 only},
		'a stemcell the step did not upload is still flagged, after the upload');

	($hook, $bosh) = stemcell_hook(
		manifest => {},
		bosh     => {bosh_io => ['1.715'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.647' => ['z1', 'z2']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok($result, 'the step succeeds');
	is_deeply($bosh->{uploads}, [], 'a stemcell on every CPI counts as present');
	like($out, qr/found 1 usable stemcell/, 'the output says so');

	($hook, $bosh) = stemcell_hook(
		manifest => {},
		bosh     => {bosh_io => ['1.715'], on_director => {'ubuntu-noble@1.647' => ['<default>']}},
	);
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{uploads}, [], 'without named CPIs, any stemcell counts as present');

	($hook, $bosh) = stemcell_hook(manifest => {}, bosh => {bosh_io => []});
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'the step fails when bosh.io lists nothing to upload');
};

subtest '(m) stemcell URL and file name shapes' => sub {
	my $parse = \&Genesis::Hook::PostDeploy::BOSH::_parse_stemcell_url;
	my %cases = (
		'https://storage.googleapis.com/bosh-core-stemcells/1.688/bosh-stemcell-1.688-openstack-kvm-ubuntu-noble.tgz'
			=> {version => '1.688', os => 'ubuntu-noble', name => 'bosh-openstack-kvm-ubuntu-noble'},
		'https://storage.googleapis.com/bosh-aws-light-stemcells/1.688/light-bosh-stemcell-1.688-aws-xen-hvm-ubuntu-noble.tgz'
			=> {version => '1.688', os => 'ubuntu-noble', name => 'bosh-aws-xen-hvm-ubuntu-noble'},
		'https://x.example/bosh-stemcell-621.94-vsphere-esxi-ubuntu-jammy-go_agent.tgz'
			=> {version => '621.94', os => 'ubuntu-jammy', name => 'bosh-vsphere-esxi-ubuntu-jammy-go_agent'},
		'https://x.example/bosh-stemcell-1.688-openstack-kvm-ubuntu-noble.tgz?X-Amz-Signature=abc'
			=> {version => '1.688', os => 'ubuntu-noble', name => 'bosh-openstack-kvm-ubuntu-noble'},
		'https://storage.googleapis.com/bosh-core-stemcells/1.688/bosh-stemcell-1.688-openstack-kvm-ubuntu-noble-raw.tgz'
			=> {version => '1.688', os => 'ubuntu-noble'},
		'https://storage.googleapis.com/bosh-core-stemcells/0.149/bosh-stemcell-0.149-warden-boshlite-ubuntu-resolute-rosetta.tgz'
			=> {version => '0.149', os => 'ubuntu-resolute'},
		'file:///home/ubuntu/stemcell-bosh-openstack-kvm-ubuntu-noble-1.383.tgz'
			=> {version => '1.383', os => 'ubuntu-noble', name => 'bosh-openstack-kvm-ubuntu-noble'},
		'/home/ubuntu/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz'
			=> {version => '1.383', os => 'ubuntu-noble', name => 'bosh-openstack-kvm-ubuntu-noble'},
		'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble?v=1.562'
			=> {version => '1.562', os => 'ubuntu-noble', name => 'bosh-openstack-kvm-ubuntu-noble'},
		'https://bosh.io/d/stemcells/bosh-vsphere-esxi-ubuntu-jammy-go_agent?v=1.1017'
			=> {version => '1.1017', os => 'ubuntu-jammy', name => 'bosh-vsphere-esxi-ubuntu-jammy-go_agent'},
		'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble' => {},
		'https://stemcells.example/custom.tgz' => {},
	);
	for my $url (sort keys %cases) {
		is_deeply({$parse->($url)}, $cases{$url}, "parses $url");
	}
};

subtest '(n) unreadable, file://, and local stemcell URLs' => sub {
	my $custom = 'https://stemcells.example/custom.tgz';
	my ($hook, $bosh) = stemcell_hook(create_env => 1, manifest => {
		resource_pools => [{stemcell => {url => $custom, sha1 => $PVE_SHA1}}],
	}, bosh => {on_director => {'ubuntu-noble@1.647' => ['<default>']}});
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	ok($result, 'a URL the step cannot read is still a pin');
	is_deeply($bosh->{executed}, [['upload-stemcell', '--sha1', $PVE_SHA1, $custom]],
		'it is uploaded with its sha1, and the director decides whether it has it');

	for my $url ('file:///home/ubuntu/stemcell-bosh-openstack-kvm-ubuntu-noble-1.383.tgz',
	             '/home/ubuntu/bosh-stemcell-1.383-openstack-kvm-ubuntu-noble.tgz') {
		($hook, $bosh) = stemcell_hook(create_env => 1, manifest => {
			resource_pools => [{stemcell => {url => $url, sha1 => $PVE_SHA1}}],
		});
		($result, $out) = capture(sub { $hook->upload_stemcells });
		ok($result, "$url is a pin");
		is_deeply($bosh->{executed}, [['upload-stemcell', '/home/ubuntu/'.($url =~ s{.*/}{}r)]],
			'it is uploaded from where genesis runs, without --sha1');
		like(flat($out), qr/ubuntu-noble\@1\.383/, 'the output names the os and version the file carries');
	}

	($hook, $bosh) = stemcell_hook(create_env => 1, manifest => {
		resource_pools => [{stemcell => {url => 'file:///home/ubuntu/stemcell-bosh-openstack-kvm-ubuntu-noble-1.383.tgz'}}],
	}, bosh => {on_director => {'ubuntu-noble@1.383' => ['<default>']}});
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{executed}, [], 'a file whose version is already on the director is not uploaded again');
};

subtest '(o) a bosh.io URL with no ?v= pins no version' => sub {
	my ($hook, $bosh) = stemcell_hook(create_env => 1, manifest => {
		resource_pools => [{stemcell => {url => 'https://bosh.io/d/stemcells/bosh-openstack-kvm-ubuntu-noble'}}],
	}, bosh => {bosh_io => ['1.715', '1.647']});
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{executed}, [], 'the URL is not uploaded as a pin');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.715'], 'the step treats the environment as unpinned');
	like(flat($out), qr/pins no stemcell version \(.*bosh-openstack-kvm-ubuntu-noble.*no version/,
		'the output says the URL names no version');
};

my $TWO_PINS = {stemcells => [
	{alias => 'default', os => 'ubuntu-noble', version => '1.647'},
	{alias => 'jammy',   os => 'ubuntu-jammy', version => '1.400'},
]};

subtest '(p) the interactive prompt' => sub {
	no warnings qw(redefine once);
	my @asked;
	my $answer = 0;
	local *Genesis::Hook::PostDeploy::BOSH::in_controlling_terminal = sub { 1 };
	local *Genesis::Hook::PostDeploy::BOSH::prompt_for_boolean = sub { push @asked, $_[0]; return $answer };

	my ($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.647']});
	$hook->{interactive} = 1;
	my ($result) = capture(sub { $hook->upload_stemcells });
	is(scalar(@asked), 1, 'the operator is asked once');
	like($asked[0] // '', qr/ubuntu-noble\@1\.647/, 'the prompt names the pinned stemcell');
	ok(!defined($result), 'declining returns undef, which is not a failure');
	is_deeply($bosh->{uploads}, [], 'nothing is uploaded');

	$answer = 1;
	($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.647']});
	$hook->{interactive} = 1;
	($result) = capture(sub { $hook->upload_stemcells });
	ok($result, 'accepting uploads the pin');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'the pinned version is uploaded');

	$answer = 0;
	@asked = ();
	($hook, $bosh) = stemcell_hook(manifest => {}, bosh => {bosh_io => ['1.715']});
	$hook->{interactive} = 1;
	($result) = capture(sub { $hook->upload_stemcells });
	is(scalar(@asked), 1, 'without a pin the operator is asked too');
	ok(!defined($result), 'and declining is not a failure');
	is_deeply($bosh->{uploads}, [], 'nothing is uploaded');

	my $steps = Test::StepsHook->new(outcomes => {stemcells => undef});
	($result) = capture(sub { $steps->perform });
	ok($result, 'a declined stemcell upload does not fail the hook');
};

subtest "(q) a version of '1.latest' is not a pin" => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => {stemcells => [{alias => 'default', os => 'ubuntu-noble', version => '1.latest'}]},
		bosh     => {bosh_io => ['1.715', '1.647']},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	like($out, qr/pins no stemcell version \(ubuntu-noble at '1\.latest'\)/, 'the output says it pins nothing');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.715'], 'the newest stemcell is uploaded');
};

subtest '(r) every pin is tried, and every failure is reported' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $TWO_PINS,
		bosh     => {bosh_io => {'ubuntu-noble' => ['1.647'], 'ubuntu-jammy' => ['1.400']},
		             fail_uploads => ['ubuntu-noble@1.647']},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'one failed pin fails the step');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647', 'ubuntu-jammy@1.400'], 'the pin after it is still uploaded');
	is_deeply($hook->{step_retries}, ['genesis test-env do upload-stemcells ubuntu-noble@1.647'],
		'only the failed pin is retried');
	like(flat($out), qr/1 of 2 pinned stemcells did not upload: - ubuntu-noble\@1\.647: .*? retry with genesis test-env do upload-stemcells ubuntu-noble\@1\.647/,
		'the failures are reported together at the end');

	($hook, $bosh) = stemcell_hook(
		manifest => $TWO_PINS,
		bosh     => {bosh_io => {'ubuntu-noble' => 'unreachable', 'ubuntu-jammy' => ['1.400']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'bosh.io being unreachable fails the step without dying');
	is_deeply($bosh->{uploads}, ['ubuntu-jammy@1.400'], 'the other pin is still uploaded');
	like(flat($out), qr/ubuntu-noble\@1\.647: Unable to reach bosh\.io.*? retry with genesis test-env do upload-stemcells ubuntu-noble\@1\.647/,
		'the error and the retry command are reported');

	($hook, $bosh) = stemcell_hook(
		manifest   => {
			%$CREATE_ENV,
			stemcells => [{alias => 'default', os => 'ubuntu-noble', version => '1.700'}],
		},
		create_env => 1,
		bosh       => {bosh_io => ['1.700'], rc => 1},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	is(scalar(@{$hook->{step_retries}}), 2, 'a failed URL upload and a failed version upload are both reported');
};

subtest '(s) a version bosh.io does not list' => sub {
	my ($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.715', '1.700']});
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	my $flat = flat($out);
	ok(defined($result) && !$result, 'the step fails');
	like($flat, qr/bosh\.io lists no ubuntu-noble stemcell at version 1\.647/, 'the error names the pin');
	like($flat, qr/genesis test-env bosh --self upload-stemcell --sha1 <sha1> <url>/,
		'the error gives the command that uploads it from another source');
	unlike($flat, qr/index may be unavailable/, 'a list without the version is not blamed on bosh.io');

	($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => []});
	($result, $out) = capture(sub { $hook->upload_stemcells });
	$flat = flat($out);
	ok(defined($result) && !$result, 'an empty list fails the step');
	like($flat, qr/bosh\.io listed no ubuntu-noble stemcells at all.*?index may be unavailable/,
		'an empty list is reported as a likely outage');
	like($flat, qr/retry with genesis test-env do upload-stemcells ubuntu-noble\@1\.647/,
		'the error gives the retry command');
	is_deeply($bosh->{uploads}, [], 'nothing is uploaded');
};

subtest '(t) a pin whose os differs from bosh-configs.stemcells.os' => sub {
	my ($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		params   => {'bosh-configs' => {stemcells => {os => 'ubuntu-jammy'}}},
		bosh     => {bosh_io => ['1.647']},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	like(flat($out), qr/bosh-configs\.stemcells\.os is ubuntu-jammy, but .*?ubuntu-noble/,
		'the mismatch is flagged');
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'the pin is still uploaded');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		params   => {'bosh-configs' => {stemcells => {os => 'ubuntu-noble'}}},
		bosh     => {bosh_io => ['1.647']},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	unlike($out, qr/bosh-configs\.stemcells\.os/, 'a matching os is not flagged');
};

subtest '(u) nothing the step uploads is flagged for deletion' => sub {
	my $custom = 'https://example.test/stemcells/bosh-stemcell-test-openstack-kvm-ubuntu-noble.tgz';
	my %unnamed = (
		create_env => 1,
		manifest   => {resource_pools => [{stemcell => {url => $custom, sha1 => $PVE_SHA1}}]},
	);
	my ($hook, $bosh) = stemcell_hook(%unnamed, bosh => {cpis => ['z1'], url_ids => {$custom => 'ubuntu-noble@1.647'},
		on_director => {'ubuntu-noble@1.647' => ['<default>'], 'ubuntu-noble@1.700' => ['z1']}});
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	ok($result, 'a pin whose name the step cannot read uploads');
	unlike(flat($out), qr{holds stemcell \S+/1\.647\b},
		'and once it is on every CPI, the director stemcell it turned out to be is not flagged');

	($hook, $bosh) = stemcell_hook(%unnamed, bosh => {cpis => ['z1'], rc => 1,
		on_director => {'ubuntu-noble@1.647' => ['<default>'], 'ubuntu-noble@1.700' => ['z1']}});
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'when that upload fails, the step fails');
	unlike(flat($out), qr/delete-stemcell/,
		'and no stemcell is offered for deletion, since any of them could be the pin it failed to upload');
	like(flat($out), qr{do upload-stemcells ubuntu-noble\@1\.647}, 'but re-uploading is still offered');

	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.647'], cpis => ['z1', 'z2'], fail_uploads => ['ubuntu-noble@1.647'],
		             on_director => {'ubuntu-noble@1.647' => ['<default>'], 'ubuntu-noble@1.690' => ['z1', 'z2']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'a pinned upload that fails fails the step');
	unlike(flat($out), qr{(?:delete-stemcell \S+|holds stemcell \S+)/1\.647\b},
		'the pin it failed to upload is not flagged, and its retry command covers it');

	($hook, $bosh) = stemcell_hook(
		manifest => {},
		bosh     => {bosh_io => ['1.715'], cpis => ['z1', 'z2'], fail_uploads => ['ubuntu-noble@1.715'],
		             on_director => {'ubuntu-noble@1.715' => ['<default>']}},
	);
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(defined($result) && !$result, 'without a pin, a failed upload of the newest stemcell fails the step');
	unlike(flat($out), qr{delete-stemcell}, 'and the stemcell it failed to upload is not offered for deletion');

	no warnings qw(redefine once);
	local *Genesis::Hook::PostDeploy::BOSH::in_controlling_terminal = sub { 1 };
	local *Genesis::Hook::PostDeploy::BOSH::prompt_for_boolean = sub { 0 };
	($hook, $bosh) = stemcell_hook(
		manifest => $DIRECTOR_DEPLOYED,
		bosh     => {bosh_io => ['1.647'], cpis => ['z1', 'z2'],
		             on_director => {'ubuntu-noble@1.647' => ['<default>'], 'ubuntu-noble@1.690' => ['z1', 'z2']}},
	);
	$hook->{interactive} = 1;
	($result, $out) = capture(sub { $hook->upload_stemcells });
	ok(!defined($result), 'declining the upload is not a failure');
	unlike(flat($out), qr{delete-stemcell \S+/1\.647\b}, 'and the pin the operator declined is not offered for deletion');
};

subtest '(v) no retry points at the unversioned addon while a version is pinned' => sub {
	# The kit's own stemcell step, run alone, so without its cpi-config need.
	my ($stems) = grep {$_->{id} eq 'stemcells'} Genesis::Hook::PostDeploy::BOSH->_post_deploy_steps;
	$stems = {%$stems, needs => {}};
	my ($hook) = stemcell_hook(manifest => $TWO_PINS, bosh => {stemcells_die => 1});
	my ($report) = capture(sub { $hook->_run_post_deploy_steps($stems) });
	is_deeply($report->{failed}[0]{retries}, [
		'genesis test-env do upload-stemcells ubuntu-noble@1.647',
		'genesis test-env do upload-stemcells ubuntu-jammy@1.400',
	], 'a step that dies before it uploads is retried with every pin');

	($hook) = stemcell_hook(manifest => {}, bosh => {stemcells_die => 1});
	($report) = capture(sub { $hook->_run_post_deploy_steps($stems) });
	is_deeply($report->{failed}[0]{retries}, ['genesis test-env do upload-stemcells'],
		'without a pin, it is retried with the addon, as before');

	($hook) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.647']});
	capture(sub { $hook->upload_stemcells });
	ok(!exists $hook->{step_retries}, 'a step that succeeds leaves no retry behind');

	is(sprintf($stems->{retry}, 'genesis test-env'), 'genesis test-env deploy',
		"when the step can't name its own retry, the retry is a deploy");

	my $steps = Test::StepsHook->new(manifest => $DIRECTOR_DEPLOYED, outcomes => {stemcells => 0});
	my ($result, $out) = capture(sub { $steps->perform });
	my $flat = flat($out);
	like($flat, qr/deploy uploads the stemcell this environment pins.*?genesis test-env do upload-stemcells ubuntu-noble\@1\.647/i,
		'the usage text names the pinned version');
	unlike($flat, qr/do upload-stemcells(?! ubuntu-noble\@1\.647)/,
		'and nothing names the addon without it');

	$steps = Test::StepsHook->new(manifest => {}, outcomes => {stemcells => 0});
	($result, $out) = capture(sub { $steps->perform });
	like(flat($out), qr/You can upload stemcells .*? by running genesis test-env do upload-stemcells /,
		'without a pin, the usage text offers the addon, as before');
};

subtest "(w) a stemcell URL variable the manifest doesn't resolve" => sub {
	for my $url ('((stemcell_url))', 'https://stemcells.example/((stemcell_version))/stemcell.tgz') {
		my ($hook, $bosh) = stemcell_hook(create_env => 1,
			manifest => {resource_pools => [{stemcell => {url => $url, sha1 => '((stemcell_sha1))'}}]},
			bosh     => {bosh_io => ['1.715']});
		$fell_back = 0;
		my ($result, $out) = capture(sub { $hook->upload_stemcells });
		my $flat = flat($out);
		ok($result, "$url does not fail the step, since the deploy itself resolved it");
		is_deeply([$bosh->{uploads}, $bosh->{executed}], [[], []], 'nothing is uploaded');
		is($bosh->{listed}, 0, 'and bosh.io is not asked for the newest stemcell');
		is($fell_back, 0, "Genesis' own upload_stemcells is not used");
		like($flat, qr/\Q$url\E.*?bosh-variables/, 'the warning names the URL and where its variable is looked up');
		unlike($flat, qr/pins no stemcell version|names no stemcell/, 'and does not say that nothing is pinned');
	}

	my ($hook, $bosh) = stemcell_hook(
		manifest => {%$DIRECTOR_DEPLOYED, resource_pools => [{stemcell => {url => '((stemcell_url))'}}]},
		bosh     => {bosh_io => ['1.715', '1.647']},
	);
	my ($result, $out) = capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'], 'a pin beside it is still uploaded');
	like(flat($out), qr/\(\(stemcell_url\)\)/, 'and the URL is still reported');

	($hook, $bosh) = stemcell_hook(create_env => 1, manifest => {resource_pools => [{stemcell => {url => '((stemcell_url))'}}]},
		bosh => {stemcells_die => 1});
	my ($stems) = grep {$_->{id} eq 'stemcells'} Genesis::Hook::PostDeploy::BOSH->_post_deploy_steps;
	$stems = {%$stems, needs => {}};
	my ($report) = capture(sub { $hook->_run_post_deploy_steps($stems) });
	is_deeply($report->{failed}[0]{retries}, ['genesis test-env deploy'],
		'a step that dies is retried with a deploy, not with the addon and no version');

	my $steps = Test::StepsHook->new(manifest => {resource_pools => [{stemcell => {url => '((stemcell_url))'}}]});
	(undef, $out) = capture(sub { $steps->perform });
	unlike($out, qr/upload-stemcells/, 'and the usage text does not offer the addon without a version');
};

subtest '(x) the stemcell type, the CPI refresh, and variable lookups' => sub {
	my %light = (params => {'bosh-configs' => {stemcells => {type => 'light'}}});
	my ($hook, $bosh) = stemcell_hook(%light, manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.647']});
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{types}, ['light'], 'a version pin is looked up on bosh.io with bosh-configs.stemcells.type');

	($hook, $bosh) = stemcell_hook(%light, manifest => {}, bosh => {bosh_io => ['1.715']});
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{types}, ['light'], 'so is the newest stemcell, without a pin');

	($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED, bosh => {bosh_io => ['1.647']});
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{types}, [undef], 'without a type, none is asked for');

	($hook, $bosh) = stemcell_hook(manifest => $DIRECTOR_DEPLOYED,
		bosh => {bosh_io => ['1.647'], stale_cpis => [], cpis => ['z1', 'z2'],
		         on_director => {'ubuntu-noble@1.647' => ['<default>']}});
	capture(sub { $hook->upload_stemcells });
	is_deeply($bosh->{uploads}, ['ubuntu-noble@1.647'],
		'the CPIs are read afresh, so a pin the cached list would count as present is uploaded');

	($hook) = stemcell_hook(manifest => $CREATE_ENV);
	my @values = $hook->_bosh_variable('((stemcell_sha1))');
	is_deeply(\@values, [$PVE_SHA1], 'a ((variable)) lookup yields its value alone in list context');
};

done_testing;
