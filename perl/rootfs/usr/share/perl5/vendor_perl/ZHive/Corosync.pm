# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of ZHive.
#
# ZHive is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# ZHive is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with ZHive.  If not, see <http://www.gnu.org/licenses/>.

package ZHive::Corosync;

use strict;
use warnings;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;

################################################################################
### Class Methods ##############################################################
################################################################################

sub init
{
	my %opts = @_;

	if (! defined($opts{cluster_name})) {
		throw("Missing required argument 'cluster_name'.");
	}

	if (! $opts{node}) {
		throw("Missing required argument 'node'.");
	}

	if (ref($opts{node}) eq 'HASH') {
		$opts{node} = [ $opts{node} ];
	}

	my $hash = {
		totem => {
			cluster_name	=> $opts{cluster_name},
			transport		=> 'udpu',
			secauth			=> 'on',
			version			=> 2,
			token			=> 5000,
			config_version	=> 0,
			rrp_mode		=> 'passive'
		},
		nodelist => { },
		quorum => {
			provider		=> 'corosync_votequorum'
		},
		logging => {
			to_syslog		=> 'yes',
			to_logfile		=> 'no',
		}
	};

	foreach my $node (@{ $opts{node} }) {
		_add_node_to_hash($hash, $node);
	}

	write_conf($hash);

	if (defined($opts{authkey})) {
		if (open(my $fh, '>', ZHive::Config->corosync->authkey())) {
			print $fh $opts{authkey};
			close($fh);
		}
		else {
			throw("Failed to write authkey: $!");
		}
	}
	else {
		gen_authkey(1);
	}

	return 1;
}

sub config_add_node
{
	my $node = shift;

	my $hash = get_config_hash();
	$hash->{totem}->{config_version}++;
	$hash = _add_node_to_hash($hash, $node);

	write_conf($hash);

	return 1;
}

sub config_remove_node
{
	my $host = shift;

	my $hash = get_config_hash();
	$hash->{totem}->{config_version}++;

	my @nodes;
	foreach my $node (@{ $hash->{nodelist}->{node} }) {
		my $keep = 1;
		foreach my $key (keys($node)) {
			if ($key =~ m!^ring\d+_addr$! && $node->{$key} eq $host) {
				$keep = 0;
				last;
			}
		}

		if ($keep) {
			push(@nodes, $node);
		}
	}

	$hash->{nodelist}->{node} = \@nodes;

	write_conf($hash);

	return 1;
}

sub get_config_hash
{
	my $config = ZHive::Config->corosync->config();

	my $hash;

	if (open(my $fh, '<', $config)) {
		$hash = _build_hash($fh);
		close($fh);
	}
	else {
		throw ("Failed to open $config: $!")
	};

	return $hash;
}

sub hash_to_conf
{
	my ($hash, $tab_count) = @_;
	$tab_count //= 0;

	my $tabs = "";

	my $t = 0;
	while ($t < $tab_count) {
		$t++;
		$tabs .= "\t";
	}

	my $file_content = "";
	foreach my $key (sort(keys(%$hash))) {
		if (ref($hash->{$key}) eq 'HASH') {
			$file_content .= "$tabs$key {\n";
			$file_content .= hash_to_conf($hash->{$key}, $tab_count+1);
			$file_content .= "$tabs}\n\n";
		}
		elsif (ref($hash->{$key}) eq 'ARRAY') {
			foreach my $h (@{ $hash->{$key} }) {
				$file_content .= "$tabs$key {\n";
				$file_content .= hash_to_conf($h, $tab_count+1);
				$file_content .= "$tabs}\n\n";
			}
		}
		else {
			$file_content .= "$tabs$key: $hash->{$key}\n";
		}
	}

	return $file_content;
}

sub gen_authkey
{
	my $force = shift;

	my $authfile = ZHive::Config->corosync->authkey();
	if (! $force && -e "$authfile") {
		throw("$authfile already exists, refusing to overwrite without specifying force.");
	}

	system(qw(corosync-keygen --less-secure), "--key-file=$authfile");
}

sub write_conf
{
	my $hash = shift;

	my $file_content = hash_to_conf($hash);

	if (open(my $fh, '>', ZHive::Config->corosync->config())) {
		print $fh $file_content;
		close($fh);
	}
	else {
		throw("Failed to open corosync.conf: $!");
	}

	return 1;
}

sub reload
{
	my ($out, $err);
	popen3([ qw/corosync-cfgtool -R/ ], undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("Failed to reload corosync: $out $err");
	}
}


################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _build_hash {
	my $fh = shift;

	our %forcearray = (
		node		=> 1,
		interface	=> 1,
	);

	my $hash;

	my $line;
	while ($line = <$fh>) {
		if ($line =~ m!^\s*(\w+)\s*{\s*(#.+)?$!) {
			my $r = $1;
			if ($forcearray{$r}) {
				push(@{ $hash->{$r} }, _build_hash($fh));
			}
			else {
				$hash->{$r} = _build_hash($fh);
			}
		}
		elsif ($line =~ m!^\s*(\w+)\s*:\s*(\S+)\s*(#.+)?$!) {
			my ($key, $val) = ($1, $2);
			$hash->{$key} = $val;
		}
		elsif ($line =~ m!^\s*}\s*(#.+)?$!) {
			last;
		}
		elsif ($line !~ m!^\s*(#.*)?$!) {
			close($fh);
			throw("Failed to parse file on line '$line'");
		}
	}

	return $hash;
}

sub _add_node_to_hash
{
	my ($hash, $node) = @_;

	_validate_node_keys($node);

	my %ids;
	foreach my $n (@{ $hash->{nodelist}->{node} }) {
		if ($node->{ring0_addr} eq $n->{ring0_addr}) {
			throw("Node $n->{ring0_addr} already exists.");
		}
		$ids{$n->{nodeid}}++;
	}

	if (! defined($node->{nodeid})) {
		my $id = 1;

		while ($ids{$id}) {
			$id++;
		}

		$node->{nodeid} = $id;
	}

	push(@{ $hash->{nodelist}->{node} }, $node);

	return $hash;
}

sub _validate_node_keys
{
	my $node = shift;

	if (! $node || ref($node) ne 'HASH') {
		throw ("_validate_node_keys: Missing or ill-formed node argument.", data => $node);
	}

	foreach my $key (keys(%$node)) {
		if (! ($key eq 'nodeid' || $key =~ m!ring\d+_addr!)) {
			throw("_validate_node_keys: Invalid node option '$key'.");
		}
	}
}


1;
__END__

=head1 NAME

ZHive::Corosync - Handles low level corosync functions like manipulating
the configuration file.


=head1 SYNOPSIS



=head2 Methods


=back
