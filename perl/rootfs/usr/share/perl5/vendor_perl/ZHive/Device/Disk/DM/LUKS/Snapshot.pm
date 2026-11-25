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

package ZHive::Device::Disk::DM::LUKS::Snapshot;
use parent 'ZHive::Device::Disk::DM::LUKS';

use strict;
use warnings;

no warnings 'redefine';

use ZHive;
use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk::SnapshotFunctions;

################################################################################
### Class Methods ##############################################################
################################################################################

sub delete
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();

	try {
		$ll_dev->delete();
	};
	catch {
		undef($@);
	};

	unlink(ZHive::Config->paths->snapshots() . '/luks/' . $self->get_name() . '.json');
}

sub _get_ll_dev_json
{
	my $self = shift;

	my $name = $self->get_name();
	my $conf = ZHive::Config->paths->snapshots() . "/luks/$name.json";
	if (! -e $conf) {
		$self->throw("_get_ll_dev_json: $name" .
			" is not open and there is no config file $conf! No way to determine ll_dev.");
	}

	my $json = read_json($conf);
	if (! defined($json->{ll_dev})) {
		$self->throw("Missing ll_dev from configuration file.");
	}

	return ZHive::Object->deserialize($json->{ll_dev});
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM::LUKS::Snapshot - Manage DM LUKS snapshot objects


=head1 SYNOPSIS

	use ZHive::Device::Disk::DM::LUKS::Snapshot;

	my $snapshot = ZHive::Device::Disk::DM::LUKS::Snapshot->new(date => I<$date>, tag => I<$tag>, name => I<$name>);

=head2 Parent

L<ZHive::Device::Disk::DM::LUKS>


=head2 Methods

=over 4

=item my $ll_dev = $snapshot->get_ll_dev();

Returns the lower level device for the snapshot.


=item $snapshot->delete();

Delete the L<ZHive::Device::Disk::DM::LUKS::Snapshot> object.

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
