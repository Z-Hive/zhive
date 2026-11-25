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

package ZHive::Device::Disk::Partition;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common qw/popen popen3/;

################################################################################
### Class Methods ##############################################################
################################################################################

sub get_start_offset
{
	my $self = shift;

	my $table = $self->get_part_info();

	return $table->{start};
}

sub get_end_offset
{
	my $self = shift;

	my $table = $self->get_part_info();

	return $table->{end};
}

sub get_size
{
	my $self = shift;

	my $table = $self->get_part_info();

	return $table->{size};
}

sub get_part_info
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	my $ll_dev_path = $ll_dev->get_path();

	my ($out, $err);
	popen3([ qw!parted --machine!, $ll_dev_path, qw!unit MiB print! ],
		undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$self->throw("Failed to get partition information for "
			. $self->get_path() . ": $err");
	}


	my $hash;
	foreach my $line (split("\n", $out)) {
		if ($line =~ m!^$ll_dev_path:[^:]*:[^:]*:[^:]*:[^:]*:(\w+):[^:]*:[^;]*;$!) {
			$hash->{type} = $1;
		}
		if ($line =~ m!^(\d+):([0-9.]+)MiB:([0-9.]+)MiB:([0-9.]+)MiB:([^:]*):([^:]*):([^;]*);$!) {
			next unless $1 == $self->get_part_num();
			$hash->{start} = $2;
			$hash->{end} = $3;
			$hash->{size} = $4;
		}
	}

	return $hash;
}

sub get_part_num
{
	my $self = shift;

	my $name = $self->get_name();
	if ($name =~ m!^\w+(\d+)$!) {
		return $1;
	}

	$self->throw("Failed to get partion number from $name");
}

sub get_ll_dev
{
	my $self = shift;

	my $path = $self->get_path();
	my $ll_dev_path = $path;
	$ll_dev_path =~ s!\d+$!!;
	my $ll_dev = ZHive::Device::Disk->detect(path => $ll_dev_path);
	$self->{ll_dev} = $ll_dev;

	return $ll_dev;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::Partition - Manage disk partitions.


=head1 SYNOPSIS

    use ZHive::Device::Disk;

    $disk = ZHive::Device::Disk->detect($path);


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item my $offset = $part->get_start_offset();

Get the starting offset of $part


=item my $offset = $part->get_end_offset();

Get the ending offset of $part


=item my $size = $part->get_size();

Get the size of $part in MiB


=item my $info = $part->get_part_info();

Get a hashref of partition information for $part. The hashref includes keys:
start (starting offset in MiB), end (ending offset in MiB), size (size in MiB),
and type (partition table type).


=item my $partnum = $part->get_part_num();

Get the partition number of $part


=item my $ll_dev = $part->get_ll_dev();

Get the disk ZHive object on which the partition exists

=back

See L<ZHive::Device::Disk> for more available methods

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
