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

package ZHive::Device::Disk::ZVM::ThinPool;
use parent 'ZHive::Device::Disk::DM::thinpool';

use strict;
use warnings;

use DBI;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk::ZVM;
use ZHive::Device::Disk::ZVM::Thin;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw();
}


################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name		=> 'name_t',
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		data_vol	=> 'zhive_disk_t',
		meta_vol	=> 'zhive_disk_t',
		blocksize	=> 'int_t'
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (defined($args{path})) {
		$args{name} = $args{path};
		$args{name} =~ s!^.+/!!g;
	}

	if (! defined($args{name})) {
		throw("You must provide either a name or a path.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($args{name});

	if (! keys(%$device)) {
		throw("Cannot find pool $args{name}");
	}

	$args{meta_vol} = $device->{segments}[0]->{args}[0];
	$args{data_vol} = $device->{segments}[0]->{args}[1];
	$args{blocksize} = $device->{segments}[0]->{args}[2];
	$args{low_water_mark} = $device->{segments}[0]->{args}[3];

	delete($args{id});

	return $class->SUPER::new(%args);
}

sub create
{
	my ($class, %args) = @_;

	# Validate that meta_vol and data_vol are block devices.
	if (ref($args{data_vol}) !~ m!^ZHive::Device::Disk!) {
		throw("data_vol must be a ZHive::Device::Disk object.");
	}
	if (ref($args{meta_vol}) !~ m!^ZHive::Device::Disk!) {
		throw("meta_vol must be a ZHive::Device::Disk object.");
	}

	$args{blocksize} //= 128;
	$args{low_water_mark} //= 0;
	$args{activate} //= 1;

	if ($args{blocksize} < 128 || $args{blocksize} > 2097152) {
		throw("blocksize must be between 128 (64KB) and 2097152 (1GB).");
	}

	if ($args{blocksize} % 128 != 0) {
		throw("blocksize must be a multiple of 128.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my $device_size = $args{data_vol}->getsize64();

	my %device = (
		name => $args{name},
		size => $device_size,
		type => 'dm',
		activate => $args{activate},
		meta => {
			next_thin_id => 1
		},
		segments => [
			{
				sector_start => 0,
				sector_end => $device_size >> 9,
				dm_target => 'thin-pool',
				args => [
					$args{data_vol},
					$args{meta_vol},
					$args{blocksize},
					$args{low_water_mark}
				]
			}
		]
	);

	$zvm->begin();

	if ($zvm->insert_device(%device)) {
		my $thinp = ZHive::Device::Disk::DM::thinpool->new(
			name => $args{name},
			meta_vol => $args{meta_vol},
			data_vol => $args{data_vol},
			blocksize => $args{blocksize}
		);

		if ($thinp->create()) {
			$zvm->commit();
		}
		else {
			throw("Failed to create thin-pool device");
		}
	}
	else {
		throw("Failed to create database entry for $args{name}");
	}

	return $class->new(name => $args{name});
}

#sub lvcreate
#{
#	my ($self, %args) = @_;
#
#	if (_get_record('volumes', 'name', $args{name})) {
#		$self->throw("A volume with the name '$args{name}' already exists.");
#	}
#
#	if (! defined($args{size})) {
#		$self->throw("Missing required argument 'size'.");
#	}
#
#	my ($size, $unit);
#
#	if ($args{size} =~ m!(\d+)([bBsSkKmMgGtTpPeE])?$!) {
#		$size = $1;
#		$unit = $2;
#	}
#	$unit //= 'b';
#
#	$size = convert_to_bytes($size, $unit);
#
#	if ($size % 512 != 0) {
#		$self->throw("Size must be a multiple of 512.");
#	}
#
#	my $tx_id = get_next_tx_id($self->get_id());
#
#	my $dbh = _dbi();
#
#	# Only commit if the volume is successfully created
#	$dbh->begin_work();
#
#	$dbh->do("INSERT INTO volumes (name, tx_id, pool_id, size) VALUES(?, ?, ?, ?)",
#		undef, $args{name}, $tx_id, $self->get_id(), $size)
#		or $self->throw("Failed to create volume $args{name}: $DBI::errstr");
#
#	$self->dm_message(0, "create_thin $tx_id");
#
#	$dbh->commit();
#	
#	my $lv = ZHive::Device::Disk::ZVM::Thin->new(name => $args{name});
#	$lv->activate();
#
#	return $lv;
#}

sub resize
{
	my ($self, $size) = @_;

	my $size_bytes;

	if ($size =~ m!(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$size_bytes = convert_to_bytes($1, $2 ? $2 : 'b');
	}

	if ($size_bytes % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	$self->SUPER::resize($size);

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($self->get_name());

	$device->{size} = $size_bytes;
	$device->{segments}[0]->{sector_end} = $size_bytes >> 9;

	$zvm->update_device($device);

	return 1;
}

sub get_pools
{
	my ($class, $name) = @_;

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my @results;
	if (defined($name)) {
		return ($class->new(name => $name));
	}
	else {
		push(@results, $zvm->get_devices_by_segment_type('thin-pool'));
	}

	my @pools;
	foreach my $p (@results) {
		push(@pools, $class->new(name => $p->{name}));
	}

	return @pools;
}


1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM::ThinPool - Manage device mapper thinpool objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::ThinPool;


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=back

See L<ZHive::Device::Disk::DM> for more available methods
