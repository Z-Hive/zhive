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

package Redmirror::Device::Interface;
use parent 'Redmirror::Device';

use strict;
use warnings;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		mac		=> 'mac_t',
		source	=> 'name_t',
		type	=> 'name_t',
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub set_mac
{
	my ($self, $mac) = @_;

	my $twig = $self->get_twig();

	$twig->first_child('mac')->set_att('address', $mac);

	return 1;
}

sub get_mac
{
	my $self = shift;

	my $twig = $self->get_twig();

	return $twig->first_child('mac')->att('address');
}

sub delete_mac
{
	my $self = shift;

	my $twig = $self->get_twig();

	$twig->first_child('mac')->delete();

	return 1;
}

1;
__END__

=head1 NAME

Redmirror::Device::Interface - Manage interface objects


=head1 SYNOPSIS

    use Redmirror::Device::Interface;

    my $interface = Redmirror::Device::Interface->from_template(I<@args>);
    my $mac = $interface->get_mac();


=head2 Parent

L<Redmirror::Device>


=head2 Methods

=over 4

=item $interface->set_mac(I<$mac>);

Set the MAC address of $interface to I<$mac>.


=item my $mac = $interface->get_mac();

Returns the MAC address of $interface.


=item $interface->delete_mac();

Delete the MAC address of $interface.

=back
