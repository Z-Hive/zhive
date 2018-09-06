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

sub create
{
	my $self = shift;

	my $pool = $self->get_pool();

	return ZHive::Device::Disk::DM::dm_create($self->get_name(),
		0, $self->get_size() / 512,
		'thin', $pool->get_path(), $self->get_id());
}

sub get_pool
{
	my $self = shift;

	my @table = $self->get_table();

	my $pool_major_minor = $table[3];
	my ($p_major, $p_minor) = split(':', $pool_major_minor);

	return ZHive::Device::Disk->detect(major => $p_major, minor => $p_minor);
}

__END__
