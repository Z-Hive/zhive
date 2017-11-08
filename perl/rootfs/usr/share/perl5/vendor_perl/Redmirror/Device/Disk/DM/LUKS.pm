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

package Redmirror::Device::Disk::DM::LUKS;
use parent 'Redmirror::Device::Disk::DM';

use strict;
use warnings;

use Redmirror::Date;
use Redmirror::Config;

use File::Copy;

################################################################################
### Class Methods ##############################################################
################################################################################

sub resize
{
	my ($self, $size) = @_;

	my $ll_dev = $self->get_ll_dev();
	$ll_dev->resize($size);

	my $txt = '';
	popen3([ qw/crytpsetup resize/, $self->get_path() ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

# To get the ll_dev we must assume that if it ends in -luks and it is
# not open, that is must be a DRBD volume. This may not hold true forever,
# but for Redmirror today it is sufficient.
sub get_ll_dev
{
	my $self = shift;

	my $ret;
	if (-b $self->{path}) {
		my ($major, $minor) = split(/:/, [ $self->get_table() ]->[6]);
		$ret = Redmirror::Device::Disk->detect(major => $major, minor => $minor);
	}
	else {
		my $p = $self->{path};
		$p =~ s!^.*/!!;
		$p =~ s!-luks$!!;

		$ret = Redmirror::Device::Disk::DRBD->new(name => $p);
	}

	return $ret;
}

sub get_name
{
	my $self = shift;

	return $self->{name} if $self->{name};

	my $path = $self->get_path();
	if (! defined($path)) {
		$self->throw("get_name: Name and path are undefined.");
	}

	$path =~ s!^.*/!!; # basename
	$path =~ s!-luks$!!;
	$self->{name} = $path;

	return $path;
}

sub snapshot
{
	my ($self, %opts) = @_;

	if (! defined($opts{name})) {
		$opts{date} //= Redmirror::Date->new();
		$opts{name} = Redmirror::Device::Disk::_snapshot_name(%opts, name => $self->get_name());
	}

	if ($opts{clone}) {
		my $path = Redmirror::Config->paths->shared() . "keys/luks/";
		my $src = "$path/" . $self->get_name() . ".gpg";
		my $dst = "$path/$opts{name}.gpg";
		if (! copy($src, $dst)) {
			$self->throw("Failed to copy GPG key: $!", data => { source => "$src", dest => "$dst" });
		}
	}

	my $ll_dev = $self->get_ll_dev();
	return $ll_dev->snapshot(%opts);
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LUKS - Manage a DM LUKS object


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LUKS;


=head2 Parent

L<Redmirror::Device::Disk::DM>


=head2 Methods

=over 4

=item $luks->resize($size);

Resize lower level device and then $luks


=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks

=back

See L<Redmirror::Device::Disk::DM> for more available methods
