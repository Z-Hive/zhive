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

package ZHive::Device::Disk::DRBD::Snapshot;
use parent 'ZHive::Device::Disk::DRBD';

use strict;
use warnings;

no warnings 'redefine';

use ZHive;
use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::API::Request;
use ZHive::Device::Disk::SnapshotFunctions;

use Sys::Hostname;

################################################################################
### Class Methods ##############################################################
################################################################################

sub from_snapshot
{
	require JSON;
	my ($self, %opts) = @_;

	my $config = $self->get_config();

	use Data::Dumper;
	print Dumper JSON::to_json($config);
}

sub get_config
{
	my $self = shift;

	$self->{_json} //= $self->_get_json();

	return $self->{_json}->{config};
}

sub get_ll_dev
{
	my $self = shift;

	# If there is no block device active and we have ll_dev populated, do nothing.
	return $self->{ll_dev} if $self->{ll_dev};

	$self->{_json} //= $self->_get_json();

	if (! defined($self->{_json}->{ll_devs})) {
		$self->throw("Missing ll_devs from configuration file.");
	}

	return $self->{ll_dev} = ZHive::Object->deserialize($self->{_json}->{ll_devs}->{hostname()});
}

sub delete
{
	my $self = shift;

	$self->{_json} //= $self->_get_json();

	my %reqs;
	foreach my $host (keys(%{ $self->{_json}->{ll_devs} })) {
		$self->{ll_dev} //= ZHive::Object->deserialize($self->{_json}->{ll_devs}->{$host});

		my $ll_dev;
		if ($host eq hostname()) {
			$ll_dev = $self->{ll_dev};
		}
		else {
			$reqs{$host} = ZHive::API::Request->new(host => $host);
			$ll_dev = $reqs{$host}->add($self->{ll_dev});
		}

		# If for some reason the lower level device snapshot is gone, we want to continue anyway
		try {
			$ll_dev->delete();
		};
		catch {
			undef($@);
		};
	}

	async_send_requests({ ignore_exceptions => 1 }, values(%reqs));

	unlink(ZHive::Config->paths->snapshots() . '/drbd/' . $self->get_name() . '.json');
}

sub _get_json
{
	my $self = shift;

	my $conf = ZHive::Config->paths->snapshots() . '/drbd/' . $self->get_name() . '.json';
	if (! -e $conf) {
		 $self->throw("get_ll_dev: " . $self->get_name() .
		 	" is not open and there is no config file $conf! No way to determine ll_dev.");
	}

	return $self->{_json} = read_json($conf);
}

sub deactivate
{
	my $self = shift;
	return $self->get_ll_dev()->deactivate();
}

sub is_active
{
	return 1;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DRBD::Snapshot - Manage DM LUKS snapshot objects


=head1 SYNOPSIS

	use ZHive::Device::Disk::DRBD::Snapshot;

	my $snapshot = ZHive::Device::Disk::DRBD::Snapshot->new(date => I<$date>, tag => I<$tag>, name => I<$name>);


=head2 Parent

L<ZHive::Device::Disk::DRBD>


=head2 Methods

=over 4

=item $snapshot->from_snapshot(I<%opts>);

Creates a new device from this snapshot. Currently prints the snapshot
configuration in JSON format for debugging purposes.


=item my $config = $snapshot->get_config();

Returns the DRBD configuration hashref stored in the snapshot metadata file.


=item my $ll_dev = $snapshot->get_ll_dev();

Returns the lower-level device object for this DRBD snapshot. The lower-level
device is retrieved from the snapshot metadata file for the local hostname and
deserialized into the appropriate ZHive::Device object.


=item $snapshot->delete();

Deletes the DRBD snapshot by removing the underlying lower-level device snapshots
on all hosts and removing the snapshot metadata file. Continues even if some
lower-level devices are already gone.


=item $snapshot->deactivate();

Deactivates the snapshot by deactivating its lower-level device.


=item my $bool = $snapshot->is_active();

Returns 1 to indicate the snapshot is considered active. DRBD snapshots are
always reported as active.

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
