# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

package Redmirror::Device::Disk::DM::LVM::LV::Thinpool;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use strict;
use warnings;

use Redmirror::Common;

use POSIX qw(strftime);

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_required
{
	return [ qw/vg name/ ];
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		data_percent => 'float_t',
		metadata_percent => 'float_t'
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub lvcreate
{
	my $self = shift;
	my %args = @_;

	my $txt;

	popen3(
		[ 'lvcreate', '-An',
			'-n', $args{name},
			'-T', $self->{vg}->get_name() . '/' . $self->{name},
			'-V', $args{size} ],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	delete $args{size};

	return Redmirror::Device::Disk::DM::LVM::LV::Thin->new(%args, vg => $self->{vg});
}

sub get_chunk_size
{
	my $self = shift;

	my @table = $self->get_table();

	return $table[5] * 512;
}

sub get_tmeta
{
	my $self = shift;

	return Redmirror::Device::Disk->detect(path => $self->get_path() . '_tmeta');
}

sub get_data_percent
{
	my $self = shift;

	return $self->{data_percent} if defined($self->{data_percent});

	my $o = popen(qw/lvs --noheading -o data_percent/, $self->get_path());
	chomp($o);

	return $self->{data_percent} = $o;
}

sub get_metadata_percent
{
	my $self = shift;

	return $self->{metadata_percent} if defined($self->{metadata_percent});

	my $o = popen(qw/lvs --noheading -o metadata_percent/, $self->get_path());
	chomp($o);

	return $self->{metadata_percent} = $o;
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM::LV::Thinpool - Manage an LVM thinpool


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM::LV::Thinpool;

    $thinpool = Redmirror::Device::Disk::DM::LVM::LV::Thinpool->new(vg => $vg, name => $name);
    $lvthin = $thinpool->lvcreate(name => $name, size => $size);


=head2 Parent

L<Redmirror::Device::Disk::DM::LVM::LV>


=head2 Methods

=over 4

=item my $lvthin = $thinpool->lvcreate(%opts);

Creates and returns a L<Redmirror::Device::Disk::DM::LVM::LV::Thin> object. Allowed arguments are:

=over 4

=item name => I<name>

Name of thin volume

=item size => I<size>[BSKMGTPE]

Size of thin volume. Default unit is M.

=back


=item my $chunk_size = $thinpool->get_chunk_size();

Returns the chunksize (in bytes) of $thinpool.


=item my $tmeta = $thinpool->get_tmeta();

Returns the tmeta of $thinpool as a
L<Redmirror::Device::Disk::DM::LVM::LV> object.


=item my $data_percent = $thinpool->get_data_percent();

Returns the thinpool's used data percentage.


=item my $metadata_percent = $thinpool->get_metadata_percent();

Returns the thinpool's used metadata percentage.


=back
