#!/usr/bin/env perl
# Unit tests for what the print-env addon prints, in hooks/addon-print-env~pe.pm.
#
# The addon's output is for a shell to eval:
#
#   eval "$(genesis <env> do print-env)"
#
# so the only thing that counts is what the shell ends up holding.
#
# Each value was written as JSON with its quotes taken off, and a
# certificate was wrapped as "$(echo -e <text>)".  The text was no longer
# quoted, so the shell took the backslash off every \n before echo saw it,
# and a certificate came out as one line with the letter n where each
# newline had been.  Any other value was at the mercy of whatever it held: a
# space, a dollar sign or a quote changed it or broke the line.
#
# spec/spec.t cannot cover this: the manifest comparison never runs an
# addon.  This file loads the real hook, scripts its exodus data, and hands
# what it prints to bash.
use strict;
use warnings;
use FindBin;
use Test::More;

BEGIN {push @INC, $ENV{GENESIS_LIB} ? $ENV{GENESIS_LIB} : $ENV{HOME}.'/.genesis/lib'}

require "$FindBin::Bin/../../hooks/addon-print-env~pe.pm";

# --- Test double -------------------------------------------------------

package Test::FakePrintEnv;

# The real hook, with only what reaches outside it scripted: the options it
# was called with, the exodus record it reads, and how it reports success.
our @ISA = ('Genesis::Hook::Addon::BOSH::PrintEnv');

sub new {my ($class, %opts) = @_; return bless {%opts}, $class}
sub env           {undef}
sub parse_options {%{$_[0]{options} || {}}}
sub exodus_data   {$_[0]{exodus}}
sub done          {1}

package main;

# printed - what the addon prints for an exodus record
sub printed {
	my ($exodus, %options) = @_;
	my $out = '';
	{
		open(my $capture, '>', \$out) or die "cannot capture: $!";
		my $stdout = select($capture);
		Test::FakePrintEnv->new(exodus => $exodus, options => {%options})->perform;
		select($stdout);
		close $capture;
	}
	return $out;
}

# held - what bash holds in a variable once it has evaluated the output
sub held {
	my ($script, $var) = @_;
	local $ENV{PRINT_ENV_OUTPUT} = $script;
	my $value = qx(bash -c 'eval "\$PRINT_ENV_OUTPUT" >/dev/null 2>&1; printf %s "\$$var"');
	return $value;
}

sub cert {"-----BEGIN CERTIFICATE-----\n$_[0]\n-----END CERTIFICATE-----"}
my ($BOSH, $CHAIN, $CREDHUB) = map {cert($_)} qw(bosh+ca/line added+chain/line credhub+ca/line);

my %EXODUS = (
	url              => 'https://10.0.0.4:25555',
	ca_cert          => "$BOSH\n",
	admin_username   => 'admin',
	admin_password   => 'plain-password',
	credhub_url      => 'https://10.0.0.4:8844',
	credhub_username => 'credhub-admin',
	credhub_password => 'another-password',
	credhub_ca_cert  => "$CREDHUB\n",
);

subtest 'a shell that evaluates the output holds each value as it is stored' => sub {
	plan tests => 9;
	my $out = printed({%EXODUS}, bosh => 1, credhub => 1);

	is(held($out, 'BOSH_ENVIRONMENT'),   $EXODUS{url},              'the director URL');
	is(held($out, 'BOSH_CLIENT'),        $EXODUS{admin_username},   'the director client');
	is(held($out, 'BOSH_CLIENT_SECRET'), $EXODUS{admin_password},   'the director client secret');
	is(held($out, 'BOSH_CA_CERT'),       $EXODUS{ca_cert},          'the director CA, newlines and all');
	is(held($out, 'CREDHUB_SERVER'),     $EXODUS{credhub_url},      'the CredHub URL');
	is(held($out, 'CREDHUB_CLIENT'),     $EXODUS{credhub_username}, 'the CredHub client');
	is(held($out, 'CREDHUB_SECRET'),     $EXODUS{credhub_password}, 'the CredHub client secret');
	is(held($out, 'CREDHUB_CA_CERT'),    "$BOSH\n$CREDHUB\n",       'the director CA and then CredHub\'s, newlines and all');
	unlike(held($out, 'BOSH_CA_CERT'), qr/-----n/, 'and no newline has become the letter n');
};

subtest 'whatever a value holds, the shell holds the same' => sub {
	plan tests => 4;
	my %awkward = (
		admin_password   => q{two words $HOME `id` "double" 'single' back\slash; & | > *},
		credhub_password => "a tab\there and a\nnewline",
		admin_username   => q{it's},
		url              => 'https://[fd00::4]:25555/?a=b&c=d',
	);
	my $out = printed({%EXODUS, %awkward}, bosh => 1, credhub => 1);
	is(held($out, 'BOSH_CLIENT_SECRET'), $awkward{admin_password},   'a secret full of what a shell acts on');
	is(held($out, 'CREDHUB_SECRET'),     $awkward{credhub_password}, 'one with a tab and a newline in it');
	is(held($out, 'BOSH_CLIENT'),        $awkward{admin_username},   'a name with a single quote in it');
	is(held($out, 'BOSH_ENVIRONMENT'),   $awkward{url},              'a URL with a query in it');
};

# CREDHUB_CA_CERT is ca_cert followed by credhub_ca_cert, and the two were
# joined with nothing between them.  A ca_cert with no final newline, as one
# edited by hand to add a chain can have, left
#
#   -----END CERTIFICATE----------BEGIN CERTIFICATE-----
#
# on one line, and the credhub CLI then takes neither certificate around it.
subtest 'the CredHub CA bundle keeps its parts on lines of their own' => sub {
	plan tests => 5;
	my $bundle = sub {
		my $out = printed({%EXODUS, @_}, credhub => 1);
		return held($out, 'CREDHUB_CA_CERT');
	};
	is($bundle->(ca_cert => $BOSH), "$BOSH\n$CREDHUB\n",
		'a director CA with no final newline is given one');
	is($bundle->(ca_cert => "$BOSH\n\n$CHAIN"), "$BOSH\n$CHAIN\n$CREDHUB\n",
		'and so is one edited to add a chain after a blank line');
	is($bundle->(ca_cert => "\n$BOSH\n \t\n$CHAIN\n\n", credhub_ca_cert => "$CREDHUB\n\n"), "$BOSH\n$CHAIN\n$CREDHUB\n",
		'blank and whitespace-only lines are left out, wherever they are');
	is($bundle->(ca_cert => undef), "$CREDHUB\n", 'a record with no director CA gives CredHub\'s alone');
	is($bundle->(ca_cert => undef, credhub_ca_cert => undef), '', 'and one with neither gives an empty value');
};

subtest 'only what was asked for is printed' => sub {
	plan tests => 4;
	my $bosh = printed({%EXODUS}, bosh => 1);
	like($bosh,   qr/^export BOSH_ENVIRONMENT=/m, '--bosh prints the director\'s variables');
	unlike($bosh, qr/CREDHUB_/,                   'and none of CredHub\'s');
	my $credhub = printed({%EXODUS}, credhub => 1);
	like($credhub,   qr/^export CREDHUB_SERVER=/m, '--credhub prints CredHub\'s variables');
	unlike($credhub, qr/BOSH_/,                    'and none of the director\'s');
};

done_testing;
