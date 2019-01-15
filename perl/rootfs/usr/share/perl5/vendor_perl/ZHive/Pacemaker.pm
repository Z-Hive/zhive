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

package ZHive::Pacemaker;

use strict;
use warnings;

use ZHive::Common;
use ZHive::Exception;

use Sys::Hostname;

################################################################################
### Class Methods ##############################################################
################################################################################

sub pcs
{
	my ($class, @action) = @_;

	my $opts = {};
	if (ref($action[0]) eq 'HASH') {
		$opts = shift(@action);
	}

	$opts->{lock} //= 1;

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	my $s;
	if ($opts->{lock}) {
		$s = _get_dc_semaphore();
		$s->down();
	}

	my ($out, $err);
	popen3([ 'pcs', @action ], undef, \$out, \$err);

	if ($opts->{lock}) {
		$s->up();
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
	require XML::LibXML::Simple;

	my $class = shift;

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

	$xml = XML::LibXML::Simple::XMLin($xml, ForceArray => [ 'rsc_location' ]);

	return _rsc_location_to_vm_host($xml->{rsc_location});
}

sub locate
{
	my ($class, $res) = @_;

	my ($loc, $err);
	popen3([ qw/crm_resource --locate --quiet --resource/, $res ], undef, \$loc, \$err);
	if (($? >> 8) != 0) {
		throw("Failed to query location for $res: $err");
	}

	chomp($loc) if defined($loc);

	return $loc;
}

sub resource_attr
{
	require XML::LibXML::Simple;

	my ($class, %opts) = @_;

	my $res = $opts{resource};
	my $type = $opts{type};
	my $key = $opts{key};

	my $xml = _parse_xml();
	$xml = $xml->{configuration}->{resources}->{primitive}->{$res};

	if ($type eq 'meta') {
		$xml = $xml->{meta_attributes}->{nvpair};
	}
	elsif ($type eq 'op') {
		$xml = $xml->{operations}->{op};
	}
	elsif ($type eq 'util') {
		$xml = $xml->{utilization}->{nvpair};
	}
	elsif ($type eq 'instance') {
		$xml = $xml->{instance_attributes}->{nvpair};
	}
	else {
		throw("Unsupported type $type.");
	}

	if (!defined($key)) {
		throw("Option 'key' is required.");
	}

	my @key = split(/,/, $key);

	do {
		my $k = shift @key;

		if (defined($xml->{$k})) {
			$xml = $xml->{$k};
		}
	} while (@key);

	my $value;
	if (ref($xml) eq 'HASH') {
		$value = $xml->{value};
	}
	else {
		$value = $xml;
	}

	return $value;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

# Caller is responsible for holding the cluster-wide lock
sub _crm_resource
{
	my ($class, @action) = @_;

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

sub _get_dc_semaphore
{
	require ZHive;
	require ZHive::Lock::Semaphore;

	my $z = ZHive->new();
	my ($dc) = $z->hv_list({ is_dc => 'true' }, '@all');
	my $dc_name = $dc->get_name();

	my $s = ZHive::Lock::Semaphore->new(name => 'cluster_edit');
	if ($dc_name ne hostname()) {
		$s = ZHive::API::Client->new(host => $dc_name)->api_set_obj($s);
	}

	return $s;
}

sub _parse_xml
{
	require XML::LibXML::Simple;

	return XML::LibXML::Simple::XMLin(
			_get_cib_xml(),
			ForceArray => [
				'rsc_location', 'nvpair', 'op', 'primitive'
			]
		);
}

sub _get_cib_xml
{
	my $dest = shift;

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

ZHive::Pacemaker - Execute pcs actions such as 'status'.


=head1 SYNOPSIS

    use ZHive::Pacemaker;

    $status = ZHive::Pacemaker->pcs('status');


=head2 Methods

=over 4

=item ZHive::Pacemaker->pcs(@action);

Execute pcs @action and return its stdout


=item $h = ZHive::Pacemaker->location_info();

Returns the following hash:

$h->{vmname}->{nodename}->{ node => nodename, score => 100, id => constraint_id }

The above hash is populated for each location constraint.


=item $location = ZHive::Pacemaker->locate($resource_name);

Returns the node where it is running or undef if stopped; throws on error.


=item my $attr = ZHive::Pacemaker->resource_attr(I<%args>);

Returns the attribute of a resource given the arguments.

Allowed arguments:

=over 4

=item resource => I<resource>

Name of the resource for which to obtain an attribute.

=item type => I<instance>|I<meta>|I<util>|I<op>

Type of attribute to obtain.

=item key => I<key1>[,I<key2>[,...]]

The name of the attribute or attribute chain to obtain. For example, if
you have an I<op> called C<start> with an attribute called C<timeout>,
then you would do the following: type => 'op', key => 'start,timeout'

=back

=back
