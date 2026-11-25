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

package ZHive::Pacemaker;

use strict;
use warnings;

use ZHive::Common;
use ZHive::API::Client;
use ZHive::Exception;
use ZHive::Object::XML;

use Sys::Hostname;

################################################################################
### Class Methods ##############################################################
################################################################################

sub pcs
{
	my ($class, @action) = @_;

	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	my $opts = {};
	if (ref($action[0]) eq 'HASH') {
		$opts = shift(@action);
	}

	$opts->{lock} //= 1;

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	my $l;
	if ($opts->{lock}) {
		$l = _get_dc_lock();
		$l->lock();
	}

	my ($out, $err);
	popen3([ 'pcs', @action ], undef, \$out, \$err);

	if ($opts->{lock}) {
		$l->unlock();
	}

	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("Unable execute action '" . join(' ', @action) . "': $out: $err");
	}

	return $out;
}

sub location_info
{
	my $class = shift;

	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	my ($xml, $err);
	popen3([ qw(cibadmin --query --local --xpath //rsc_location) ], undef, \$xml, \$err);
	if (($? >> 8) != 0) {
		# This error means that there are no location constraints:
		if ($err =~ /No such device or address/) {
			return {};
		}
		throw("Unable to query CIB: $err");
	}

	if ($xml !~ m!^<xpath-query!) {
		$xml = "<xpath-query>$xml</xpath-query>";
	}

	my $oxml = ZHive::Object::XML->new(xml => $xml);
	my $hash = $oxml->get_hash('xpath-query.rsc_location' => 'id');

	return _rsc_location_to_vm_host($hash->{'xpath-query'}->{rsc_location});
}

sub locate
{
	my ($class, $res) = @_;

	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	my ($loc, $err);
	popen3([ qw/crm_resource --locate --quiet --resource/, $res ], undef, \$loc, \$err);
	if (($? >> 8) != 0) {
		# Resource not registered in Pacemaker; it has no location.
		return undef if $err =~ /not found/;
		throw("Failed to query location for $res: $err");
	}

	chomp($loc) if defined($loc);

	# crm_resource --locate may report multiple nodes for a failed resource,
	# which is unreliable; return undef to indicate an unknown location.
	return undef if defined($loc) && $loc =~ /\n/;

	return $loc;
}

sub resource_attr
{
	my ($class, %opts) = @_;

	my $res = $opts{resource};
	my $type = $opts{type};
	my $key = $opts{key};

	if (! defined($res)) {
		throw("Missing required argument resource");
	}

	if (! defined($type)) {
		throw("Missing required argument type");
	}

	if (! defined($key)) {
		throw("Missing required argument key");
	}

	my $hash = _parse_xml();
	$hash = $hash->{configuration}->{resources}->{primitive}->{$res};

	if ($type eq 'meta') {
		$hash = $hash->{meta_attributes}->{nvpair};
	}
	elsif ($type eq 'op') {
		$hash = $hash->{operations}->{op};
	}
	elsif ($type eq 'util') {
		$hash = $hash->{utilization}->{nvpair};
	}
	elsif ($type eq 'instance') {
		$hash = $hash->{instance_attributes}->{nvpair};
	}
	else {
		throw("Unsupported type $type.");
	}

	my @key = split(/,/, $key);

	do {
		my $k = shift @key;

		if (defined($hash->{$k})) {
			$hash = $hash->{$k};
		}
	} while (@key);

	my $value;
	if (ref($hash) eq 'HASH') {
		$value = $hash->{value};
	}
	else {
		$value = $hash;
	}

	return $value;
}

sub crm_mon
{
	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	my $oxml = ZHive::Object::XML->new(xml => popen(qw/crm_mon -r -X/));
	my $hash = $oxml->get_hash(
			'crm_mon.failures.failure' => 'op_key',
			'crm_mon.node_attributes.node.attribute' => 'name=value',
			'crm_mon.node_attributes.node' => 'name=attribute',
			'crm_mon.node_history.node' => 'name=resource_history',
			'crm_mon.nodes.node' => 'name',
			'crm_mon.resources.resource.node' => 'name',
			'crm_mon.resources.resource' => 'id',
			'crm_mon.resources.clone.resource.node' => 'name',
			'crm_mon.resources.clone.resource' => 'role',
			'crm_mon.resources.clone' => 'id'
		);

	$hash = $hash->{crm_mon};

	my $resources = {};
	if (defined($hash->{resources}) && defined($hash->{resources}->{resource})) {
		$resources = $hash->{resources}->{resource};
	}

	my $rsc_location = ZHive::Pacemaker->location_info();
	my $vm_assignments;
	foreach my $vmname (keys %{ $rsc_location }) {
		foreach my $c (values %{ $rsc_location->{$vmname} }) {
			# Pacemaker will only start a resource on a node
			# with a positive score, so skip negative scores
			next if ($c->{score} < 0);
			if (! defined($vm_assignments->{$vmname}) || $vm_assignments->{$vmname}->{score} < $c->{score}) {
				$vm_assignments->{$vmname} = $c;
			}
		}
	}

	# Fix up resource node and assignments.
	foreach my $resource (keys(%$resources)) {
		my @nodes = keys(%{ $resources->{$resource}->{node} });
		$resources->{$resource}->{assigned_node} = $vm_assignments->{$resource}->{node};
		if ($resources->{$resource}->{active} eq 'true') {
			$resources->{$resource}->{node} = $nodes[0];
		}
		else {
			$resources->{$resource}->{node} = '';
		}
	}

	# Fix up clone node. ocf:linbit:drbd is an example of a clone resource.
	foreach my $clone (keys(%{ $hash->{resources}->{clone} })) {
		foreach my $role (keys(%{ $hash->{resources}->{clone}->{$clone}->{resource} })) {
			my @nodes = keys(%{ $hash->{resources}->{clone}->{$clone}->{resource}->{$role}->{node} });
			$hash->{resources}->{clone}->{$clone}->{resource}->{$role}->{node} = $nodes[0];
		}
	}

	# In some new version of Pacemaker, crm_mon -r -X stopped reporting failed VMs using the "failed" attribute.
	# Now it reports a failure if there exists any failures in the <failures> structure. If this is the case, then
	# poke the resource "failed" flag as true.
	if (exists($hash->{failures}) && exists($hash->{failures}->{failure}) && ref($hash->{failures}->{failure}) eq 'HASH') {
		foreach my $key (keys(%{ $hash->{failures}->{failure} } )) {
			my $res = $key;
			$res =~ s/_.*//;

			# If a resource name has an underscore in it, the above
			# expression is too greedy, so we need to find the actual
			# resource name.
			my @potentials = grep { index($_, $res) != -1 } keys(%$resources);
			foreach my $p (@potentials) {
				if (index($key, "${p}_") != -1) {
					$res = $p;
					last;
				}
			}

			# Cloned resources are missed above, don't populate their failure state.
			next unless defined($resources->{$res});

			my $f      = $hash->{failures}->{failure}->{$key};
			my $reason = $f->{exitreason};

			# Pacemaker 2.1.9 does not capture OCF exit reasons from stderr.
			# The resource agent stores the failure reason as a reboot-scoped
			# node attribute (zhive-failure-<rsc>) so we can surface it here.
			if (!$reason) {
				my $node_attrs = $hash->{node_attributes}->{node}->{$f->{node}} // {};
				$reason = $node_attrs->{"zhive-failure-$res"};
			}

			# Final fallback: construct a readable message from the task, node,
			# and numeric exit status that are always present in the failure record.
			if (!$reason) {
				my $task   = $f->{task}          // 'operation';
				my $node   = $f->{node}          // '';
				my $status = $f->{'exit-status'} // '';
				$reason    = $task . ($node   ? " on $node"     : '')
				                   . ($status ? " (exit $status)" : ' failed');
			}

			$resources->{$res}->{failed}         = 'true';
			$resources->{$res}->{failure_reason} = $reason;
		}
	}

	# Filters for list() functions require that all items in the
	# list have all keys being filtered, so set failure_reason to
	# '' if there is no failure.
	$resources->{$_}->{failure_reason} //= '' foreach (keys(%$resources));

	return $hash;

}

sub is_active
{
	popen(qw/systemctl --quiet is-active pacemaker.service/);
	if (($? >> 8) == 0) {
		return 1;
	}

	return 0;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

# Caller is responsible for holding the cluster-wide lock
sub _crm_resource
{
	my ($class, @action) = @_;

	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	my ($out, $err);
	popen3([ 'crm_resource', @action ], undef, \$out, \$err);

	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("Unable execute crm_resource '" . join(' ', @action) . "': $out: $err");
	}

	return $out;
}

# Convert the per-id keyed hash coming from cibadmin to a $h->{vm}->{host}->{*} hashref
sub _rsc_location_to_vm_host
{
	my $rsc_locations = shift;

	my %ret;
	foreach my $c (keys %{ $rsc_locations }) {
		my $constraint = $rsc_locations->{$c};
		$ret{$constraint->{rsc}}->{$constraint->{node}} = {
			id		=> $c,
			score	=> $rsc_locations->{$c}->{score},
			node	=> $constraint->{node}
		};

		# Convert INFINITY to an arbitrarily large number, since it must be a integer.
		$ret{$constraint->{rsc}}->{$constraint->{node}}->{score} =~ s/INFINITY/99999999999999/;
		$ret{$constraint->{rsc}}->{$constraint->{node}}->{score} = int($ret{$constraint->{rsc}}->{$constraint->{node}}->{score});
	}

	return \%ret;
}

sub _get_dc_lock
{
	require ZHive::Lock::DLM;

	return ZHive::Lock::DLM->new(name => 'cluster_edit');
}

sub _parse_xml
{
	my $oxml = ZHive::Object::XML->new(xml => _get_cib_xml());
	my $hash = $oxml->get_hash(
		'cib.status.node_state.lrm.lrm_resources.lrm_resource' => 'id',
		'cib.status.node_state' => 'id',
		'cib.configuration.resources.primitive.*.nvpair' => 'name',
		'cib.configuration.resources.primitive.*.op' => 'name',
		'cib.configuration.resources.primitive' => 'id',
		'cib.configuration.constraints.rsc_location' => 'id',
		'cib.configuration.crm_config.cluster_property_set.nvpair' => 'name=value',
		'cib.configuration.nodes.node.instance_attributes.nvpair' => 'name=value',
		'cib.configuration.nodes.node' => 'uname'
	);
	$hash = $hash->{cib};

	return $hash;
}

sub _get_cib_xml
{
	my $dest = shift;

	if (! is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	# Presently, cibadmin --local --query is equivilent to `pcs cluster cib`, but
	# cibadmin is faster. If this diverges, replace cibadmin with `pcs cluster cib`:
	my $err;
	my $result = popen3([ qw/cibadmin --local --query/ ], undef, $dest, \$err);
	my $rc = $?;

	if (($rc >> 8) != 0) {
		throw("Unable to query local cib: $err");
	}

	return $result;
}

1;
__END__

=head1 NAME

ZHive::Pacemaker - Execute pcs actions such as 'status'


=head1 SYNOPSIS

    use ZHive::Pacemaker;

    $status = ZHive::Pacemaker->pcs('status');


=head2 Parent

None


=head2 Methods

=over 4

=item ZHive::Pacemaker->pcs(I<@action>);

Execute pcs @action and return its stdout


=item $h = ZHive::Pacemaker->location_info();

Returns the following hash:

$h->{vmname}->{nodename}->{ node => nodename, score => 100, id => constraint_id }

The above hash is populated for each location constraint.


=item $location = ZHive::Pacemaker->locate(I<$resource_name>);

Returns the node where it is running or undef if stopped; throws on error.


=item my $attr = ZHive::Pacemaker->resource_attr(I<%args>);

Returns the attribute of a resource given the arguments.

Allowed arguments:

=over 4

=item B<resource> I<name>

Name of the resource for which to obtain an attribute.

=item B<type> I<instance>|I<meta>|I<util>|I<op>

Type of attribute to obtain.

=item B<key> I<key1>[,I<key2>[,...]]

The name of the attribute or attribute chain to obtain. For example, if
you have an I<op> called C<start> with an attribute called C<timeout>,
then you would do the following: type => 'op', key => 'start,timeout'

=back


=item my $crm_mon = ZHive::Pacemaker->crm_mon();

Runs `crm_mon -r -X` and converts the XML to a hashref and returns it.


=item my $bool = ZHive::Pacemaker::is_active()

Returns 1 if the Pacemaker service is active, otherwise returns 0.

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
