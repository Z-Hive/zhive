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

package ZHive::HV;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Common qw/option_filter/;
use ZHive::Config;
use ZHive::Exception;
use ZHive::Pacemaker;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	return {
		name => 'hostname_t',
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
	};
}

sub _class_vars_required
{
	return [ qw/name/ ];
}

sub _api_local
{
	return { get_name => 1 };
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub get_name
{
	my $self = shift;

	return $self->{name};
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	if (! keys(%filters)) {
		throw("Missing filters");
	}

	my $valid_filters = _valid_filters();
	my $base_groupdir = ZHive::Config->paths->groups() . '/hv';

	my $nodes = status();

	foreach my $node (keys(%$nodes)) {
		$nodes->{$node}->{reason_standby} = $nodes->{$node}->{attributes}->{reason_standby};
		$nodes->{$node}->{reason_standby} //= '';
	}

	my $h;
	foreach my $filter (keys(%filters)) {
		if ($filter eq 'name') {
			$h->{name} = {
				input => [ keys(%$nodes) ],
				filter => $filters{$filter},
				groupdir => $base_groupdir,
				noun => 'HV',
				case_sensitive => 1,
				defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
			};
			next;
		}
		if ($filter eq 'id') {
			$h->{id} = {
				input => [ map { $nodes->{$_}->{id} } keys(%$nodes) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'HV',
				defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
			};
			next;
		}
		if ($filter eq 'reason_standby') {
			$h->{reason_standby} = {
				input => [ map { $nodes->{$_}->{reason_standby} } keys(%$nodes) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'HV',
				defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
			};
			next;
		}

		if (! $valid_filters->{$filter} ) {
			throw("Invalid filter $filter");
		}

		$h->{$filter} = {
			input => [ keys(%{ $valid_filters->{$filter} }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'HV',
			validate_filters => defined($opts->{validate_filters}) ? $opts->{validate_filters} : 1
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$nodes)))) {
		push(@ret, ZHive::HV->new(name => $hash->{name}));
	}

	if (wantarray) {
		return sort { $a->{name} cmp $b->{name} } @ret;
	}
	elsif (@ret > 1) {
		throw("More than one match found but caller expected single result.");
	}
	else {
		return $ret[0];
	}
}

sub status
{
	my $self = shift;

	my $crm_mon = ZHive::Pacemaker->crm_mon();

	my $status = $crm_mon->{nodes}->{node};
	my $attrs = $crm_mon->{node_attributes}->{node};
	$status->{$_}->{attributes} = $attrs->{$_} foreach(keys(%$status));

	if (defined($self) && ref($self)) {
		return $status->{$self->get_name()};
	}

	return $status;
}

sub get_attributes
{
	my $self = shift;

	my $status = $self->status();

	return $status->{attributes};
}

sub get_attribute
{
	my ($self, $attribute) = @_;

	my $attributes = $self->get_attributes();

	return $attributes->{$attribute};
}

sub _valid_filters
{
	my @true_false = ( qw(true false) );

	return {
		is_dc => { map { $_ => 1 } @true_false },
		maintenance => { map { $_ => 1 } @true_false },
		online => { map { $_ => 1 } @true_false },
		standby => { map { $_ => 1 } @true_false },
	}
}

1;
__END__

=head1 NAME

ZHive::HV - Manage ZHive hypervisor objects


=head1 SYNOPSIS

    use ZHive::HV;

    $hv = ZHive::HV->new(name => $name);


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $name = $hv->get_name();

Returns the name of $hv

=item my @drbds = ZHive::HV->list(%filters);

Returns an array of L<ZHive::HV> objects given the provided filters. Each
filter must be an arrayref. All filters support groups (prefixed with @),
negation (prefixed with ^), and regex (/regex/).


Supported filters are:

=over 4

=item name

Valid VM names or groups

=item id

Corosync ID of HV. Takes a numerical value.

=item is_dc

Indicator on whether or not an HV is the domain controller. Takes true
or false.

=item maintenance

Whether or not HV is in maintenance mode. Takes true or false.

=item online

Whether or not HV is online. Takes true or false.

=item standby

Whether or not HV is in standby. Takes true or false.

=item reason_standby

If HV is in standby, it will have a reason (defaulting to
administrative). You can filter on what the reason is.

=back


=item my $status = $hv->status();

Returns a hashref of status details for $hv. Can also be called as
ZHive::HV::status(), in which case the hashref is keyed on the names of
all HVs in the cluster.

Keys in the hashref for status are as follows:

=over 4

=item expected_up

true/false on whether or not the HV is expected to be up.

=item is_dc

true/false on whether or not the HV is the domain controller.

=item standby

true/false on whether or not the HV is in standby.

=item unclean

true/false on whether or not the HV is in an unclean state.

=item name

Name of the HV

=item resources_running

The number of resources running on HV.

=item online

true/false on whether or not the HV is online.

=item maintenance

true/false on whether or no the HV is in maintenance mode.

=item shutdown

true/false on whether or not the HV is shutdown.

=item id

The Corosync ID of the HV.

=item attributes

A hashref of the attributes for the HV and their values.

=back


=item my $attrs = $hv->get_attributes();

Returns a hashref of the attributes for $hv.

=item my $attr = $hv->get_attribute($attribute);

Returns the value of $attribute for $hv.

=back
