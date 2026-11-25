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

package ZHive::Device::Disk::LVM::LV::Thin::Snapshot;
use parent 'ZHive::Device::Disk::LVM::LV::Thin';

use strict;
use warnings;

use ZHive::Common;
use ZHive::Device::Disk;
use ZHive::Device::Disk::SnapshotFunctions;

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::LV::Thin::Snapshot - Manage LVM thin-provisioned snapshot devices


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::LV::Thin::Snapshot;

    my $snapshot = ZHive::Device::Disk::LVM::LV::Thin::Snapshot->new(%opts);


=head2 Parent

L<ZHive::Device::Disk::LVM::LV::Thin>


=head2 Methods

Device and lifecycle methods are inherited from L<ZHive::Device::Disk::LVM::LV::Thin>.
Snapshot activation is provided by L<ZHive::Device::Disk::SnapshotFunctions>.

=over 4

=item $snapshot->activate(force => 1);

Activates the snapshot device. The C<force> option is required. See
L<ZHive::Device::Disk::SnapshotFunctions>.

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
