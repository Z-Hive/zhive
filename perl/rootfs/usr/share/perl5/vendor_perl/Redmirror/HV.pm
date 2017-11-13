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

package Redmirror::HV;
use parent 'Redmirror::Object';

use strict;
use warnings;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	return {
		hv_name					=> 'hostname_t',
		hv_resources_running	=> 'int_t',
		hv_online				=> 'int_t',
		hv_node_id				=> 'int_t',
		hv_is_dc				=> 'int_t',
		hv_maint_mode			=> 'int_t',
		hv_standby				=> 'int_t',
		hv_attributes			=> 'HASH',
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
	return [ qw/hv_name/ ];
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

	return $self->{hv_name};
}

1;
__END__

=head1 NAME

Redmirror::HV - Manage Redmirror hypervisor objects


=head1 SYNOPSIS

    use Redmirror::HV;

    $hv = Redmirror::HV->new(hv_name => $name);


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $name = $hv->get_name();

Returns the name of $hv

=back
