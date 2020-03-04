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

package ZHive::Device::Disk::DM::thin;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name		=> 'name_t',
		size		=> 'int_t',
		pool_vol	=> 'zhive_disk_t',
		dev_id		=> 'int_t'
	};
}

sub _class_vars_required
{
	return [ qw/name size pool_vol dev_id/ ];
}

sub new
{
	my $class = shift;
	my %args = @_;

	my @table;
	if (defined($args{name}) && ! defined($args{pool_vol})) {
		@table = ZHive::Device::Disk::DM::dm_table($args{name});
		if ($table[0]->[2] ne 'thin') {
			throw("$args{name} is not a thin object (" . $table[0]->[2] . ")");
		}

		$args{size}     = $table[0]->[1] << 9;
		$args{pool_vol} = ZHive::Device::Disk->detect(major_minor => $table[0]->[3]);
		$args{dev_id}   = $table[0]->[4];
	}

	return $class->SUPER::new(%args);
}

sub activate
{
	my $self = shift;

	return 1 if $self->is_active();

	my $pool = $self->get_pool();

	return ZHive::Device::Disk::DM::dm_create($self->get_name(),
		[ 0, $self->get_size() >> 9,
		'thin', $pool->get_path(), $self->get_dev_id() ]);
}

sub create
{
	my $self = shift;

	return $self->activate();
}

sub deactivate
{
	my $self = shift;

	return 1 if ! $self->is_active();

	return $self->dm_remove();
}

sub resize
{
	my ($self, $size) = @_;

	my $pool = $self->get_pool();
	$self->dm_reload(0, $size >> 9,
		join(' ', 'thin', $pool->get_path(), $self->get_dev_id()));

	$self->{size} = $size;

	return 1;
}

sub get_pool
{
	my $self = shift;

	return $self->{pool_vol};
}

sub get_dev_id
{
	my $self = shift;

	return $self->{dev_id} if defined($self->{dev_id});

	if (! $self->is_active()) {
		$self->throw("Cannot get id of inactive device");
	}

	my @table = $self->dm_table();

	return $self->{dev_id} = $table[4];
}

sub get_size
{
	my $self = shift;

	return $self->{size};
}

sub discard
{
	my ($self, $offset) = @_;
	$offset //= 0;

	my ($out, $err);
	popen3([ qw/blkdiscard --offset/, $offset, $self->get_path() ],
		undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		$self->throw("Failed to discard $self->{name}: $out $err");
	}

	return 1;
}

1;
__END__
