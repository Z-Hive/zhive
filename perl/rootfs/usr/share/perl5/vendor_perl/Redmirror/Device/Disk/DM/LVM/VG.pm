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

package Redmirror::Device::Disk::DM::LVM::VG;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Common;
use Redmirror::Device::Disk::DM::LVM;
use Redmirror::Device::Disk::DM::LVM::LV;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
	};
}

sub _class_vars_required
{
	return [ qw/name/ ];
}

# Our parent is not Redmirror::Device::Disk so we must define our own:
sub _api_local
{
	return {
		get_name => 1,
		get_path => 1
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub get_name
{
	my $self = shift;

	return $self->{name};
}

sub get_path
{
	my $self = shift;

	return "/dev/$self->{name}";
}

sub get_lv_by_name
{
	my $self = shift;
	my $lv_name = shift;

	return undef if not $lv_name;

	my $vg_name = $self->{name};
	if ($lv_name =~ m!(^[^/]+)/([^/]+)$!) {
		$vg_name = $1;
		if ($vg_name ne $self->{name}) {
			$self->throw("Volume group $self->{name} is not the same as the volume group for the LV requested: $lv_name");
		}
		$lv_name = $2;
	}

	my $lv_class = Redmirror::Device::Disk::DM::LVM::detect_class("$vg_name/$lv_name");
	my $lv = $lv_class->new(name => $lv_name, vg => $self);

	return $lv;
}

sub get_extent_size_kb
{
	my $self = shift;

	my $err;
	my $ext_size = popen3([ 'vgs', $self->{name}, qw/-o vg_extent_size --noheading --units k/ ],
		undef,
		undef,
		\$err
	);

	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	chomp($ext_size);
	$ext_size =~ s/\..*$//;
	$ext_size =~ s/^\s+//;

	return $ext_size;
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM::VG - manage LVM volume group


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM::VG;

    $vg = Redmirror::Device::Disk::DM::LVM::VG->new(name => $name);


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $name = $vg->get_name();

Returns the name of $vg


=item my $path = $vg->get_path();

Returns the path of $vg


=item my $lv = $vg->get_lv_by_name($name);

Returns an LV object of the name $name


=item my $ext_size = $vg->get_extent_size_kb();

Returns the extend size in kb


=back
