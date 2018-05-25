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

package ZHive::Device::Disk::DM;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

use ZHive::Common qw/popen popen3/;
use ZHive::Exception;

################################################################################
### Class Methods ##############################################################
################################################################################

sub dm_create
{
	my ($class, $name, $offset, $length, $table) = @_;

	my ($out, $err);
	popen3([ qw/dmsetup create/, $name, '--table', "$offset $length $table" ],
		undef, \$out, \$err);

	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("Failed to create table for $name: $out $err");
	}

	return 1;
}

sub dm_remove
{
	my $self = shift;

	return _dmsetup('remove', $self->{name});
}

sub dm_message
{
	my ($self, $sector, $message) = @_;

	return _dmsetup('message', $self->{name}, $sector, $message);
}

sub dm_resume
{
	my $self = shift;

	return _dmsetup('resume', $self->{name});
}

sub dm_suspend
{
	my $self = shift;

	return _dmsetup('suspend', $self->{name});
}

sub dm_reload
{
	my ($self, $offset, $length, $table) = @_;

	return _dmsetup('reload', $self->{name}, '--table', "$offset $length $table");
}

sub dm_table
{
	my $self = shift;

	my $table = _dmsetup('table', $self->{path});
	chomp($table);

	return split(/\s+/, $table);
}

sub _dmsetup
{
	my @args = @_;

	my ($out, $err);
	popen3([ 'dmsetup', @args ], undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("ZHive::Device::Disk::DM::_dmsetup: Failed to call `dmsetup "
			. join(' ', @args) . "`: $out $err");
	}

	if (defined($out)) {
		return $out;
	}

	return 1;
}


1;
__END__

=head1 NAME

ZHive::Device::Disk::DM - Manage device mapper objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk;

    $disk = ZHive::Device::Disk->detect($path);
    @table = $disk->dm_table();


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item my @table = $disk->dm_table();

Returns the dmsetup table of $disk.

=back

See L<ZHive::Device::Disk> for more available methods
