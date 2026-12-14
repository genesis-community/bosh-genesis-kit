#!/usr/bin/env perl
# Every module a hook loads must ship with Perl.
#
# Genesis runs on operator and CI machines that have no CPAN installs, so a
# hook that loads a CPAN module fails there.  This test reads each hook's
# `use` and `require` statements and checks every module against the list
# of modules that shipped with Perl 5.36, the oldest Perl we support.
#
# Modules that Genesis itself provides (Genesis, Genesis::*, and Service::*)
# and modules the kit carries under hooks/ are allowed.
use strict;
use warnings;
use FindBin;
use File::Find;
use Module::CoreList;
use Test::More;

my $hooks = "$FindBin::Bin/../../hooks";
my $perl  = '5.036';

# A module loaded for a reason that has been ruled acceptable, by file.
my %allowed = (
	# A debugging aid, loaded inside an eval that tolerates its absence.
	'terminate.pm' => 'Pry',
);

my (@files, %local);
find(sub {
	return unless -f && /\.pm$/;
	push @files, $File::Find::name;
	(my $name = $_) =~ s/\.pm$//;
	$local{$name} = 1;
}, $hooks);

ok(scalar(@files), 'found the kit hooks');

for my $file (sort @files) {
	(my $short = $file) =~ s{^\Q$hooks\E/}{};
	open(my $fh, '<', $file) or die "Cannot read $file: $!";
	my $in_pod = 0;
	my @bad;
	while (my $line = <$fh>) {
		$in_pod = 1 if $line =~ /^=[a-z]/;
		if ($in_pod) { $in_pod = 0 if $line =~ /^=cut\b/; next }
		next if $line =~ /^\s*#/;
		while ($line =~ /(?:^|[;{(]|\beval\s+["'])\s*(?:use|require)\s+([A-Za-z_][\w:]*)/g) {
			my $module = $1;
			next if $module =~ /^v?\d/ || $module =~ /^[a-z]/;     # version or pragma
			next if $module =~ /^(?:Genesis|Service)(?:::|$)/;     # shipped by Genesis
			next if $local{$module};                               # carried by the kit
			next if ($allowed{$short} || '') eq $module;
			next if Module::CoreList::is_core($module, undef, $perl);
			push @bad, "$module (line $.)";
		}
	}
	close($fh);
	is_deeply(\@bad, [], "$short loads only modules that ship with Perl");
}

done_testing;
