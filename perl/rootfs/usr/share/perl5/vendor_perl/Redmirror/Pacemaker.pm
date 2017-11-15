# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

package Redmirror::Pacemaker;

use strict;
use warnings;

use Redmirror::Common;
use Redmirror::Exception;

################################################################################
### Class Methods ##############################################################
################################################################################

sub pcs
{
	my ($class, @action) = @_;

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	my ($out, $err);
	popen3([ 'pcs', @action ], undef, \$out, \$err);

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

	my $xml;
	if (defined($opts{_attr_hash})) {
		$xml = $opts{_attr_hash};
	}
	else {
		my $err;
		popen3([ qw/crm_resource --query-xml -r/, $res ], undef, \$xml, \$err);
		if (($? >> 8) != 0) {
			$xml //= '';
			$err //= '';
			throw("$err: $xml");
		}

		$xml =~ s/^\s*[^<]+//s;
		$xml = XML::LibXML::Simple::XMLin($xml, ForceArray => [ 'nvpair', 'op' ]);
	}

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

1;
__END__

=head1 NAME

Redmirror::Pacemaker::CIB - Stage bulk pcs actions to be commited together


=head1 SYNOPSIS

    use Redmirror::Pacemaker;

    $status = Redmirror::Pacemaker->pcs('status');


=head2 Methods

=over 4

=item Redmirror::Pacemaker->pcs(@action);

Execute pcs @action and return its stdout


=item $h = Redmirror::Pacemaker->location_info();

Returns the following hash:

$h->{vmname}->{nodename}->{ node => nodename, score => 100, id => constraint_id }

The above hash is populated for each location constraint.


=item $location = Redmirror::Pacemaker->locate($resource_name);

Returns the node where it is running or undef if stopped; throws on error.


=item my $attr = Redmirror::Pacemaker->resource_attr(I<%args>);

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
