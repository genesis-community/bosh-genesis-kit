#!/usr/bin/env perl
# Unit tests for the pve-ha-dlb feature: the ops files overlay/cpis/pve-ha.yml
# and overlay/cpis/pve-ha-proto.yml.
#
# spec/spec.t cannot cover either file. Both load only when the ocfp feature is
# active, and no ocfp env can be spec-tested (see the NOTE in spec/spec.t). So
# this file applies the two ops files with bosh int, the way genesis does,
# against a stub of the manifest overlay/cpis/pve-base.yml produces.
#
# bosh-proxmox-cpi 0.10.0 moved HA control into the pve.ha block and removed
# nine pve.placement keys. Its job template fails the render when a manifest
# sets any of them, even to false, which used to break both create-env and the
# director's own CPI job for every env with this feature.
#
# Required cases:
#   (a) the director's own CPI job gets pve.ha with mode auto and DLB
#       registration, keeps the soft anti-affinity switch that the HA rule
#       needs, and keeps the shared-ISO guard.
#   (b) no removed pve.placement key appears anywhere in the rendered
#       manifest, on the director job or on cloud_provider.
#   (c) placement keys the manifest already carries survive, because the ops
#       file patches only placement.anti_affinity.enabled.
#   (d) pve-ha.yml alone leaves cloud_provider untouched, and pve-ha.yml
#       applies to a director-deployed manifest that has no cloud_provider.
#   (e) pve-ha-proto.yml gives cloud_provider the same pve.ha block and the
#       shared-ISO guard, and no placement key.
use strict;
use warnings;
use FindBin;
use File::Temp qw/tempdir/;
use JSON::PP;
use Test::More;

my $KIT   = "$FindBin::Bin/../..";
my $OPS   = "$KIT/overlay/cpis/pve-ha.yml";
my $PROTO = "$KIT/overlay/cpis/pve-ha-proto.yml";

ok(-f $OPS,   'overlay/cpis/pve-ha.yml exists');
ok(-f $PROTO, 'overlay/cpis/pve-ha-proto.yml exists');

my $tmp = tempdir(CLEANUP => 1);

sub write_file {
	my ($path, $body) = @_;
	open my $fh, '>', $path or die "cannot write $path: $!";
	print $fh $body;
	close $fh;
	return $path;
}

# The stub of what overlay/cpis/pve-base.yml leaves behind for a create-env
# env: the director's own CPI job properties and the cloud_provider block.
my $PROTO_MANIFEST = write_file("$tmp/proto.yml", <<'YAML');
---
instance_groups:
- name: bosh
  jobs:
  - name: director
    release: bosh
  - name: pve_cpi
    release: bosh-proxmox-cpi
  properties:
    director:
      cpi_job: pve_cpi
    pve:
      node: test-pve-node
      vm_storage: test-vm-storage
cloud_provider:
  template:
    name: pve_cpi
    release: bosh-proxmox-cpi
  properties:
    pve:
      node: test-pve-node
      vm_storage: test-vm-storage
YAML

# A director-deployed env has no cloud_provider block. This one also already
# carries placement keys, so the test can see that they survive.
my $DEPLOYED_MANIFEST = write_file("$tmp/deployed.yml", <<'YAML');
---
instance_groups:
- name: bosh
  jobs:
  - name: pve_cpi
    release: bosh-proxmox-cpi
  properties:
    pve:
      node: test-pve-node
      placement:
        enabled: true
        az_map:
          z1: [test-pve-node]
        anti_affinity:
          enabled: false
YAML

# Apply the ops files in the order blueprint.pm adds them, and hand back the
# rendered tree.
sub apply_ops {
	my ($manifest, @ops) = @_;
	my $flags = join(' ', map { "-o '$_'" } @ops);
	my $out = qx{bosh int '$manifest' $flags 2>&1};
	die "bosh int failed:\n$out" if $? != 0;
	my $rendered = write_file("$tmp/rendered.yml", $out);
	my $json = qx{spruce json '$rendered' 2>&1};
	die "spruce json failed:\n$json" if $? != 0;
	return decode_json($json);
}

sub director_pve {
	my ($tree) = @_;
	my ($bosh) = grep { $_->{name} eq 'bosh' } @{ $tree->{instance_groups} };
	return $bosh->{properties}{pve};
}

# The nine pve.placement keys bosh-proxmox-cpi 0.10.0 removed, as paths under
# a pve properties block.
my @REMOVED = (
	[qw/anti_affinity use_ha_rules/],
	[qw/anti_affinity strict/],
	[qw/pin_az_via_ha_rules/],
	[qw/pin_az_strict/],
	[qw/dlb enabled/],
	[qw/dlb az_name/],
	[qw/dlb manage_cluster_crs/],
	[qw/dlb require_shared_storage/],
	[qw/exclude_maintenance_nodes/],
);

sub removed_keys_in {
	my ($pve) = @_;
	my @found;
	for my $path (@REMOVED) {
		my $node = $pve->{placement};
		for my $seg (@$path) {
			$node = (ref($node) eq 'HASH' && exists $node->{$seg}) ? $node->{$seg} : undef;
			last unless defined $node;
		}
		push @found, join('.', 'pve.placement', @$path) if defined $node;
	}
	return @found;
}

my $HA = { mode => 'auto', dlb => { enabled => JSON::PP::true } };

subtest 'the director job gets the pve.ha block and keeps its guards' => sub {
	my $pve = director_pve(apply_ops($PROTO_MANIFEST, $OPS, $PROTO));
	is_deeply($pve->{ha}, $HA, 'pve.ha sets mode auto and DLB registration');
	ok($pve->{placement}{anti_affinity}{enabled}, 'pve.placement.anti_affinity.enabled is true, which the HA rule needs');
	ok($pve->{require_shared_iso_for_ha}, 'pve.require_shared_iso_for_ha is true');
	is($pve->{node}, 'test-pve-node', 'the properties pve-base.yml set are untouched');
};

subtest 'no removed placement key is rendered' => sub {
	my $tree = apply_ops($PROTO_MANIFEST, $OPS, $PROTO);
	is_deeply([removed_keys_in(director_pve($tree))], [], 'none on the director job');
	is_deeply([removed_keys_in($tree->{cloud_provider}{properties}{pve})], [], 'none on cloud_provider');
};

subtest 'placement keys the manifest already carries survive' => sub {
	my $pve = director_pve(apply_ops($DEPLOYED_MANIFEST, $OPS));
	ok($pve->{placement}{enabled}, 'pve.placement.enabled is kept');
	is_deeply($pve->{placement}{az_map}, { z1 => ['test-pve-node'] }, 'pve.placement.az_map is kept');
	ok($pve->{placement}{anti_affinity}{enabled}, 'pve.placement.anti_affinity.enabled is turned on');
	is_deeply($pve->{ha}, $HA, 'and pve.ha is set');
};

subtest 'pve-ha.yml leaves cloud_provider to the proto file' => sub {
	my $tree = apply_ops($PROTO_MANIFEST, $OPS);
	my $cp = $tree->{cloud_provider}{properties}{pve};
	ok(!exists $cp->{ha}, 'cloud_provider has no pve.ha from pve-ha.yml alone');
	ok(!exists $cp->{require_shared_iso_for_ha}, 'and no shared-ISO guard');

	my $deployed = apply_ops($DEPLOYED_MANIFEST, $OPS);
	ok(!exists $deployed->{cloud_provider}, 'a director-deployed manifest gets no cloud_provider block');
};

subtest 'pve-ha-proto.yml covers the create-env CPI' => sub {
	my $cp = apply_ops($PROTO_MANIFEST, $OPS, $PROTO)->{cloud_provider}{properties}{pve};
	is_deeply($cp->{ha}, $HA, 'cloud_provider gets the same pve.ha block');
	ok($cp->{require_shared_iso_for_ha}, 'and the shared-ISO guard');
	ok(!exists $cp->{placement}, 'and no placement key');
	is($cp->{node}, 'test-pve-node', 'and keeps the properties pve-base.yml set');
};

done_testing;
