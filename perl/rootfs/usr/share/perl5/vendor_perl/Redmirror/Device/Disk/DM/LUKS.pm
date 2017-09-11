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

package Redmirror::Device::Disk::DM::LUKS;
use parent 'Redmirror::Device::Disk::DM';

use strict;
use warnings;

sub resize
{
	my ($self, $size) = @_;

	my $ll_dev = $self->get_ll_dev();
	$ll_dev->resize($size);

	my $txt = '';
	popen3([ qw/crytpsetup resize/, $self->get_path() ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

sub get_ll_dev
{
	my $self = shift;

	my ($major, $minor) = split(/:/, [ $self->get_table() ]->[7]);

	return Redmirror::Device::Disk->detect(major => $major, minor => $minor);
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LUKS - Manage a DM LUKS object


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LUKS;


=head2 Parent

L<Redmirror::Device::Disk::DM>


=head2 Methods

=over 4

=item $luks->resize($size);

Resize lower level device and then $luks


=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks

=back

See L<Redmirror::Device::Disk::DM> for more available methods
