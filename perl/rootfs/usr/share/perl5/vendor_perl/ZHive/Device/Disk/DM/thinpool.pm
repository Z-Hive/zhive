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

package ZHive::Device::Disk::DM::thinpool;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name			=> 'name_t',
		meta_vol		=> 'zhive_disk_t',
		data_vol		=> 'zhive_disk_t',
		blocksize		=> 'int_t',
		low_water_mark	=> 'int_t',
		features		=> 'ARRAY'
	};
}

sub _class_vars_required
{
	return [ qw/name meta_vol data_vol blocksize/ ];
}

# thin-pool <metadata dev> <data dev> <data block size (sectors)> \
#           <low water mark (blocks)> [<number of feature args> [<arg>]*]
sub new
{
	my $class = shift;
	my %args = @_;

	$args{features} //= [];

	if ($args{path}) {
		$args{name} //= $args{path};
		$args{name} =~ s!.*/!!g;
	}

	my @table;
	if (defined($args{name}) && ! defined($args{meta_vol})) {
		@table = ZHive::Device::Disk::DM::dm_table($args{name});
		if ($table[0]->[2] ne 'thin-pool') {
			throw("$args{name} is not a thin-pool object (" . $table[0]->[2] . ")");
		}

		$args{meta_vol}       = ZHive::Device::Disk->detect(major_minor => $table[0]->[3]);
		$args{data_vol}       = ZHive::Device::Disk->detect(major_minor => $table[0]->[4]);
		$args{blocksize}      = $table[0]->[5];
		$args{low_water_mark} = $table[0]->[6];
		if ($table[0]->[7] > 0) {
			for (my $i = 8; $i < 8 + $table[0]->[7]; $i++) {
				push(@{ $args{features} }, $table[0]->[$i]);
			}
		}
	}
	else {
		$args{low_water_mark} //= 0;
	}

	return $class->SUPER::new(%args);
}

sub create
{
	my $self = shift;

	return 1 if $self->is_active();

	my $num_features = @{ $self->{features} };

	my $data_vol = $self->{data_vol};
	my $meta_vol = $self->{meta_vol};

	return ZHive::Device::Disk::DM::dm_create($self->get_name(),
		[ 0, $data_vol->getsize64() / 512,
		'thin-pool', $meta_vol->get_path(), $data_vol->get_path,
		$self->{blocksize}, $self->{low_water_mark}, $num_features, @{ $self->{features} } ]);
}

sub create_thin
{
	my ($self, $dev_id) = @_;

	return $self->dm_message(0, "create_thin $dev_id");
}

sub create_snap
{
	my ($self, $dev_id, $orig_id) = @_;

	return $self->dm_message(0, "create_snap $dev_id $orig_id");
}

sub delete_thin
{
	my ($self, $dev_id) = @_;

	return $self->dm_message(0, "delete $dev_id");
}

sub set_transaction_id
{
	my ($self, $curr_id, $new_id) = @_;

	return $self->dm_message(0, "set_transaction_id $curr_id $new_id");
}

sub reserve_metadata_snap
{
	my $self = shift;

	return $self->dm_message(0, 'reserve_metadata_snap');
}

sub release_metadata_snap
{
	my $self = shift;

	return $self->dm_message(0, 'release_metadata_snap');
}

1;
__END__
