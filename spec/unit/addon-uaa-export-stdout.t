#!/usr/bin/env perl
# Unit tests for the user export of hooks/addon-uaa.pm.
#
# `genesis <env> do uaa users export [<file>]` writes the export to the named
# file, or prints it when no file is named.  Both must produce the same YAML,
# through Genesis's own save_to_yaml_file, so the addon needs no YAML module
# from CPAN.
#
# Required cases:
#   (a) the export printed to stdout is the YAML the file export writes.
#   (b) that YAML carries the export's keys.
use strict;
use warnings;
use FindBin;
use File::Temp qw/tempdir/;
use Test::More;

# A fixed clock keeps the export's timestamp the same across both calls.
BEGIN { *CORE::GLOBAL::localtime = sub { 'Sun Dec 13 12:00:00 2026' } }

require "$FindBin::Bin/../../hooks/addon-uaa.pm";

my $pkg = 'Genesis::Hook::Addon::BOSH::Uaa';
{
	no strict 'refs';
	no warnings 'redefine';
	*{"${pkg}::check_prerequisites"} = sub { 1 };
	*{"${pkg}::ensure_authenticated"} = sub { 1 };
	*{"${pkg}::uaa_cmd"} = sub { {success => 1, output => "userName: admin\nid: 0001\n"} };
	*{"${pkg}::info"} = sub { 1 };
}
local $ENV{USER} = 'operator';
my $addon = bless({}, $pkg);

my $dir = tempdir(CLEANUP => 1);
$addon->users_export("$dir/users.yml");
my $from_file = do { local $/; open(my $fh, '<', "$dir/users.yml") or die $!; <$fh> };

my $from_stdout = '';
{
	open(my $saved, '>&', \*STDOUT) or die $!;
	close(STDOUT);
	open(STDOUT, '>', "$dir/stdout") or die $!;
	$addon->users_export();
	close(STDOUT);
	open(STDOUT, '>&', $saved) or die $!;
	$from_stdout = do { local $/; open(my $fh, '<', "$dir/stdout") or die $!; <$fh> };
}

subtest '(a) stdout matches the file export' => sub {
	ok(length($from_file), 'the file export wrote YAML');
	is($from_stdout, $from_file, 'stdout carries the same YAML');
};

subtest '(b) the export carries its keys' => sub {
	like($from_stdout, qr/^exported_by: operator$/m, 'exported_by');
	like($from_stdout, qr/^exported_at: /m, 'exported_at');
	like($from_stdout, qr/^raw_uaac_output: /m, 'raw_uaac_output');
	like($from_stdout, qr/^users: \[\]$/m, 'users');
	like($from_stdout, qr/^groups: \[\]$/m, 'groups');
};

done_testing;
