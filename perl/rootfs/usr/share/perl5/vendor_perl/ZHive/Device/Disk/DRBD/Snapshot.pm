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
