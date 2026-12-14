#!/usr/bin/env perl
# Direct assertions on the bloc_worker UAA client that the
# bloc-worker-integration addon creates for the bloc worker.
#
# The bloc worker reads a director through `ocfp bosh access`, which takes the
# UAA address, the UAA CA, and the client id and secret from the exodus data of
# the director's environment. The client must hold bosh.read and nothing else,
# so the worker can list and read and can never change a director.
#
# The golden manifests under spec/results can be regenerated, and a
# regeneration would quietly bless a wider authority list. This test therefore
# reads the addon overlay and kit.yml itself and compares them with values
# typed in below, so the grant type, authority, scope, secret source, and the
# exodus key names can only change by editing this file as well.
#
# Operators in the overlay (vault, concat) stay as literal strings, because
# the files are only converted to JSON here and never merged.
use strict;
use warnings;
use FindBin;
use JSON::PP;
use Test::More;

my $KIT     = "$FindBin::Bin/../..";
my $ADDON   = "$KIT/overlay/addons/bloc-worker-integration.yml";
my $DOOMS   = "$KIT/overlay/addons/doomsday-integration.yml";
my $KIT_YML = "$KIT/kit.yml";

my $SECRET = '(( vault meta.vault "/users/bloc-worker:password" ))';

# graft json converts a file without evaluating its operators.
sub load_yaml {
	my ($path) = @_;
	die "cannot find $path\n" unless -f $path;
	my $json = qx{graft json '$path' 2>&1};
	die "graft json failed on $path:\n$json\n" if $? != 0;
	return decode_json($json);
}

ok(-f $ADDON, 'the bloc-worker-integration addon exists') or BAIL_OUT('no addon');

my $addon = load_yaml($ADDON);
my $kit   = load_yaml($KIT_YML);

# The addon puts its UAA properties on the uaa job of the bosh instance group.
my ($group) = grep { $_->{name} eq 'bosh' } @{ $addon->{instance_groups} };
ok($group, 'the addon extends the bosh instance group') or BAIL_OUT('no bosh instance group');
my ($uaa) = grep { $_->{name} eq 'uaa' } @{ $group->{jobs} };
ok($uaa, 'the addon extends the uaa job') or BAIL_OUT('no uaa job');
my $clients = $uaa->{properties}{uaa}{clients} || {};

# --- the client itself ---------------------------------------------------------
is_deeply(
	[ sort keys %$clients ],
	[ 'bloc_worker' ],
	'the addon defines exactly the bloc_worker client'
);

my $client = $clients->{bloc_worker} || {};

is_deeply(
	$client,
	{
		'authorities'            => 'bosh.read',
		'authorized-grant-types' => 'client_credentials',
		'override'               => JSON::PP::true,
		'scope'                  => '',
		'secret'                 => $SECRET,
	},
	'bloc_worker carries exactly the expected properties and values'
);

# The same facts again, one by one, so a failure names the property.
is($client->{'authorized-grant-types'}, 'client_credentials',
	'client_credentials is the only grant type');
is($client->{scope}, '',
	'scope is empty, so the client cannot act as a user');
ok($client->{override}, 'override is set so a redeploy resets the secret');
is($client->{secret}, $SECRET,
	'the secret comes from /users/bloc-worker:password');

# Any authority beyond bosh.read lets the worker change a director, so name
# the offender when there is one.
my @authorities = split /\s*,\s*/, ($client->{authorities} // '');
is_deeply([ sort @authorities ], [ 'bosh.read' ],
	'the only authority is bosh.read');
my @extra = grep { $_ ne 'bosh.read' } @authorities;
is(scalar(@extra), 0, 'no extra authority' . (@extra ? ': ' . join(', ', @extra) : ''));

# The worker never shares a client with another consumer.
my $doomsday = load_yaml($DOOMS);
my ($dgroup) = grep { $_->{name} eq 'bosh' } @{ $doomsday->{instance_groups} };
my ($duaa)   = grep { $_->{name} eq 'uaa' } @{ $dgroup->{jobs} };
isnt($client->{secret}, $duaa->{properties}{uaa}{clients}{doomsday}{secret},
	'the secret is not the doomsday client secret');

# --- the exodus keys -------------------------------------------------------------
# `ocfp bosh access` (src/clis/ocfp/internal/boshaccess/access.go) reads these
# names, so they are spelled out here and in the golden manifests and nowhere
# else in this kit.
my $exodus = $addon->{exodus} || {};

is_deeply(
	[ sort keys %$exodus ],
	[ qw/
		bloc_worker_client_id
		bloc_worker_client_secret
		uaa_ca_cert
		uaa_url
	/ ],
	'the addon publishes exactly the four access keys'
);

is($exodus->{uaa_url}, '(( concat "https://" params.static_ip ":8443" ))',
	'the exodus UAA url is the director address on the UAA port');
is($exodus->{uaa_ca_cert}, '(( vault meta.vault "/ssl/ca:certificate" ))',
	'the exodus UAA CA is the director CA certificate');
is($exodus->{bloc_worker_client_id}, 'bloc_worker',
	'the exodus client id is the literal bloc_worker');
is($exodus->{bloc_worker_client_secret}, $SECRET,
	'the exodus client secret is the same vault path the client uses');

# --- the generated secret --------------------------------------------------------
my $creds = $kit->{credentials}{'+bloc-worker-credentials'} || {};
is_deeply(
	$creds,
	{ 'users/bloc-worker' => { password => 'random 64' } },
	'kit.yml generates users/bloc-worker:password as random 64 and nothing else'
);
ok(!exists $kit->{credentials}{'+doomsday-credentials'}{'users/bloc-worker'},
	'the doomsday credentials do not carry the bloc worker secret');

done_testing;
