# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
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

use Sys::Hostname;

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

	my $transport = get_version() >= 3 ? 'knet' : 'udpu';

	my $hash = {
		totem => {
			cluster_name	=> $opts{cluster_name},
			transport		=> $transport,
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
		foreach my $key (keys(%$node)) {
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

	my $file_content = _hash_to_conf($hash);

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

sub node_online
{
	my $node = shift;

	my $member = get_member($node);
	if (! $member) {
		throw("Unable to determine membership of $node.");
	}

	my $status = $member->{status};
	if (defined($status) && $status eq 'joined') {
		return 1;
	}
	else {
		return 0;
	}
}

our $tree;
sub query
{
	return $tree if $tree;

	if (! open(IN, "corosync-cmapctl|")) {
		throw("Unable to run corosync-cmapctl: $!");
	}

	my $line;
	my %cmap;
	while (defined($line = <IN>)) {
		chomp($line);

		my ($key, $type, $value) = ($line =~ m/^(\S+) (\S+) = (.+)$/);

		my @cmap = split(/\./, $key);

		my $t = \%cmap;

		while (@cmap) {
			my $k = shift @cmap;

			if (@cmap == 0) {
				$t->{$k} = $value;
			}
			else {
				$t->{$k} = {} unless defined($t->{$k});
				$t = $t->{$k};
			}
		}
	}
	close(IN);

	return $tree = \%cmap;
}

sub get_version
{
	my $o = popen('corosync', '-v');

	if ($o =~ m!^Corosync Cluster Engine, version '(\d+)\.(\d+)\.(\d+)'!) {
		return $1;
	}

	throw("Unable to parse version from output: $o");
}

sub get_node_count
{
	my $joined = shift;

	my $members = get_members();

	my $count;
	if ($joined) {
		$count = scalar(grep { $_->{status} eq 'joined' } values(%$members));
	}
	else {
		$count = scalar(keys(%$members));
	}

	return $count;
}

sub get_nodeid
{
	my $hostname = shift;
	$hostname //= hostname();
	my $member = get_member($hostname);

	return $member->{nodeid};
}

sub get_node_by_id
{
	my $id = shift;

	my $hash = get_config_hash();
	foreach my $node (@{ $hash->{nodelist}->{node} }) {
		if ($node->{nodeid} == $id) {
			return $node;
		}
	}

	return undef;
}

sub get_member
{
	my $node = shift;

	my $members = get_members();

	return $members->{$node};
}

sub get_members
{
	my $tree = query();

	my $nodelist = hashdive($tree, 'nodelist', 'node');

	my $temp;
	if (get_version() < 3) {
		$temp = hashdive($tree, 'runtime', 'totem', 'pg', 'mrp', 'srp', 'members');
	}
	else {
		$temp = hashdive($tree, 'runtime', 'members');
	}

	my $members;
	foreach my $idx (keys(%$nodelist)) {
		my $m = $nodelist->{$idx}->{name};
		if (! $m) {
			$m = $nodelist->{$idx}->{ring0_addr};
		}
		$members->{$m} = $temp->{$nodelist->{$idx}->{nodeid}};
		$members->{$m}->{nodeid} = $nodelist->{$idx}->{nodeid};
		$members->{$m}->{ring0_addr} = $nodelist->{$idx}->{ring0_addr};
		if (defined($nodelist->{$idx}->{ring1_addr})) {
			$members->{$m}->{ring1_addr} = $nodelist->{$idx}->{ring1_addr};
		}
	}

	return $members;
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

sub _hash_to_conf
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
			$file_content .= _hash_to_conf($hash->{$key}, $tab_count+1);
			$file_content .= "$tabs}\n\n";
		}
		elsif (ref($hash->{$key}) eq 'ARRAY') {
			foreach my $h (@{ $hash->{$key} }) {
				$file_content .= "$tabs$key {\n";
				$file_content .= _hash_to_conf($h, $tab_count+1);
				$file_content .= "$tabs}\n\n";
			}
		}
		else {
			$file_content .= "$tabs$key: $hash->{$key}\n";
		}
	}

	return $file_content;
}

sub _validate_node_keys
{
	my $node = shift;

	if (! $node || ref($node) ne 'HASH') {
		throw ("_validate_node_keys: Missing or ill-formed node argument.", data => $node);
	}

	foreach my $key (keys(%$node)) {
		if ($key eq 'nodeid' || $key =~ m!ring\d+_addr!) {
			next;
		}
		elsif (get_version() >= 3 && $key eq 'name') {
			next;
		}
		else {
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

    use ZHive::Corosync;

    my $coro_hash = ZHive::Corosync->get_config_hash();

=head2 Methods

=over 4

=item ZHive::Corosync::init(I<%opts>);

Initialize a Corosync cluster on the specified node.

Options:

=over 4

=item B<cluster_name> I<name>

Name of the cluster

=item B<node> I<hash>

Hash of the following format:

=over 4

{ ring0_addr => $fqdn, ring1_addr => $ip }

=back

Note that ring1_addr is optional.

=item B<authkey> I<authkey>

Authorization key to be stored in ZHive::Config->corosync->authkey(). If
not specified, one is generated.

=back


=item Corosync::config_add_node(I<$node>);

Add a node to the Corosync cluster. I<$node> is in the same format as
passed to ZHive::Corosync::init();


=item Corosync::config_remove_node(I<$host>);

Remove I<$host> from the Corosync cluster. I<$host> is the
same as ring0_addr from the node in ZHive::Corosync::init() or
Corosync::config_add_node().


=item Corosync::get_config_hash();

Return a hashref of the Corosync cluster configuration.


=item Corosync::gen_authkey()

Generates an authkey and saves it to ZHive::Config->corosync->authkey()


=item Corosync::write_conf(I<$hash>)

Reads the content of I<$hash> and saves it to
ZHive::Config->corosync->config() in the expected format.


=item Corosync::reload();

Reloads Corosync to re-read the configuration file.


=item my $online_status = Corosync::node_online(I<$hostname>)

Returns 1 if I<$hostname> is online, otherwise returns 0.

=item my $hashref = Corosync::query();

Returns the result of corosync-cmapctl as a hashref.


=item my $version = Corosync::get_version();

Returns the major version number of the installed Corosync package by parsing
the output of corosync -v.


=item my $count = Corosync::get_node_count([I<$joined>]);

Returns the total number of nodes in the cluster. If I<$joined> is true, returns
only the count of joined nodes. Calls get_members() internally.


=item my $nodeid = Corosync::get_nodeid([I<$hostname>]);

Returns the node ID for the specified I<$hostname>. If I<$hostname> is not provided,
uses the local hostname.


=item my $node = Corosync::get_node_by_id(I<$id>);

Returns the node configuration hashref for the given node I<$id>, or undef if not found.


=item my $member = Corosync::get_member(I<$node>);

Returns the member information hashref for the specified I<$node> from the cluster
membership data.


=item my $members = Corosync::get_members();

Returns a hashref containing all cluster members with their current status information.
The structure is keyed by node name with values containing nodeid and status.

=back

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut
