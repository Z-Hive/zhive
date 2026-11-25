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

package ZHive::Device::Disk::Removable;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		path    => 'path_spaces_t',
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub insert
{
	my ($self, $media) = @_;

	my $twig = $self->get_twig();

	my $target = $twig->first_child('target');
	$target->set_att('tray', 'closed');

	my $source = $twig->first_child('source');
	if (defined($source)) {
		my $dev = $source->att('file');
		$dev //= $source->att('dev');
		
		$self->throw("There is already media in this removable device: $dev");
	}

	$twig->insert_new_elt('last_child', 'source', { file => $media });

	return 1;
}

sub eject
{
	my $self = shift;

	my $twig = $self->get_twig();

	my $source = $twig->first_child('source');

	my $dev;
	if (defined($source)) {
		$dev = $source->att('file');
		$dev //= $source->att('dev');

		$source->delete();
	}

	return $dev;
}

sub has_media
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $source = $twig->first_child('source');

	return 1 if defined($source);
	return 0;
}

1;
__END__

=head1 NAME

ZHive::Device::Removable - Manage removable devices, such as CDROMs


=head1 SYNPOSIS

    use ZHive::Device::Removable;

    my $device = ZHive::Device->from_xml($xml);
    my $disk = $device->eject();


=head2 Parent

L<ZHive::Device>


=head2 Methods

=over 4

=item $dev->insert(I<$path>);

Update the XML of $dev to use the source media I<$path>.

Throws if $dev has a source already, otherwise returns 1.


=item my $path = $dev->eject();

Remove the source media from the XML of $dev.

Returns the path of the media or undefined if none exists.


=item my $bool = $dev->has_media();

Returns 1 if $dev has media in it, otherwise returns 0.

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
