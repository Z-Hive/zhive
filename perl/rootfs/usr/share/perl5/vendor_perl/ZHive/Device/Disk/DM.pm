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

package ZHive::Device::Disk::DM;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

use ZHive::Common qw/popen/;

################################################################################
### Class Methods ##############################################################
################################################################################

sub get_table
{
	my $self = shift;

	my $table = popen(qw/dmsetup table/, $self->{path});
	chomp($table);

	return split(/\s+/, $table);
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM - Manage device mapper objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk;

    $disk = ZHive::Device::Disk->detect($path);
    $table = $disk->get_table();


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item my $table = $disk->get_table();

Returns the dmsetup table of $disk.

=back

See L<ZHive::Device::Disk> for more available methods
