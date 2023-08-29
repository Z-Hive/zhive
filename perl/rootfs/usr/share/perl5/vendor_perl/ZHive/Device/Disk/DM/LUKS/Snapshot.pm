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

package ZHive::Device::Disk::DM::LUKS::Snapshot;
use parent 'ZHive::Device::Disk::DM::LUKS';

use strict;
use warnings;

use ZHive;
use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk::SnapshotFunctions;

################################################################################
### Class Methods ##############################################################
################################################################################

sub get_ll_dev
{
	my $self = shift;

	# If there is no block device active and we have ll_dev populated, do nothing.
	return $self->{ll_dev} if $self->{ll_dev};

	my $conf = ZHive::Config->paths->snapshots() . '/luks/' . $self->get_name() . '.json';
	if (! -e $conf) {
		$self->throw("get_ll_dev: " . $self->get_name() .
			" is not open and there is no config file! No way to determine ll_dev.");
	}

	my $json = read_json($conf);
	if (! defined($json->{ll_dev})) {
		$self->throw("Missing ll_dev from configuration file.");
	}

	my $ll_dev = ZHive::Object->deserialize($json->{ll_dev});

	$self->{ll_dev} = $ll_dev;

	return $ll_dev;
}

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
