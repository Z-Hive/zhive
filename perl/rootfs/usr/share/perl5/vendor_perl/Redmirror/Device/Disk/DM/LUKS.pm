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
use Redmirror::Common;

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

sub activate
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}
	$ll_dev->activate();

	my $daemon_file = Redmirror::Config->gpg->daemon_file();
	my $key_dir = Redmirror::Config->paths->gpg->key_dir();

	if (! -e $daemon_file) {
		$self->throw("No daemon file found. Is the GPG agent running?");
	}

	my $daemon_info;
	if (open(my $fh, '<', $daemon_file)) {
		$daemon_info = <$fh>;
		close($fh);

		if ($daemon_info =~ m!(GPG_AGENT_INFO)=([^;]+);!) {
			$ENV{$1} = $2;
		}
		else {
			$self->throw("Failed to get GPG_AGENT_INFO");
		}
	}

	my $key_file = "$key_dir/" . $self->get_name() . ".gpg";

	my ($key, $out, $err);
	popen3([ qw/gpg --yes --no-tty -d/, $key_file ], undef, \$key, \$err);
	my $rc = $?;

	if (($rc >> 8) != 0) {
		$self->throw("Failed decrypt key: $err");
	}

	popen3([ qw!cryptsetup luksOpen!, $ll_dev->get_path(), qw!lukstest-luks --key-file -! ],
	$key, \$out, \$err);
	$rc = $?;

	if (($rc >> 8) != 0) {
		$self->throw("Failed to unlock volume: $err");
	}

	return 1;
}

sub deactivate
{
	my $self = shift;

	my ($out, $err);
	popen3([ qw!cryptsetup luksClose!, $self->get_path() ], undef, \$out, \$err);
	my $rc = $?;

	if (($rc >> 8) != 0) {
		$self->throw("Failed to close LUKS volume: $err");
	}

	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}
	$ll_dev->deactivate();

	return 1;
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


=item $luks->activate();

Unlock $luks as /dev/mapper/$luks->{name}-luks. Activates lower level
devices prior to attempt to unlock the volume.


=item $luks->deactivate();

Lock $luks and then deactivate the lower level devices.


=back

See L<Redmirror::Device::Disk::DM> for more available methods
