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

package ZHive::Device::Disk::LVM::PV;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common;
use ZHive::Lock;

################################################################################
### Class Methods ##############################################################
################################################################################

sub delete
{
	my $self = shift;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/pvremove/, $self->get_path() ],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return 1;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::PV - manage LVM physical volume


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::PV;

    $pv = ZHive::Device::Disk::LVM::PV->new(path => $path);


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item $pv->delete();

Delete $pv

=back
