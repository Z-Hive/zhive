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

package ZHive::Device::Disk::DM::LUKS;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

use ZHive::Date;
use ZHive::Config;
use ZHive::Common;

use File::Copy;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		ll_dev => 'zhive_disk_t'
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub activate
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}
	$ll_dev->activate();

	my $daemon_file = ZHive::Config->gpg->daemon_file();
	my $key_dir = ZHive::Config->paths->gpg->key_dir();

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

	my @options;
	my $help_out;
	popen3([ qw/cryptsetup --help/ ], undef, \$help_out, undef);

	foreach my $opt ('--allow-discards', '--perf-same_cpu_crypt', '--perf-submit_from_crypt_cpus') {
		if (index($help_out, $opt) != -1) {
			push(@options, $opt);
		}
	}

	popen3([ qw!cryptsetup luksOpen!, @options, $ll_dev->get_path(), qw!lukstest-luks --key-file -! ],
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

sub snapshot
{
	my ($self, %opts) = @_;

	if ($opts{clone}) {
		my $path = ZHive::Config->paths->gpg->key_dir();
		my $src = "$path/" . $self->get_name() . ".gpg";
		my $dst = "$path/$opts{name}.gpg";
		if (! copy($src, $dst)) {
			$self->throw("Failed to copy GPG key: $!", data => { source => "$src", dest => "$dst" });
		}
	}

	my $ll_dev = $self->get_ll_dev();
	return $ll_dev->snapshot(%opts);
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

sub get_ll_dev
{
	my $self = shift;

	# If there is a block device active, then we can get the ll_dev from dmsetup table.
	if (-b $self->{path}) {
		my ($major, $minor) = split(/:/, [ $self->get_table() ]->[6]);
		$self->{ll_dev} = ZHive::Device::Disk->detect(major => $major, minor => $minor);
	}
	# If there is no block device active and we have ll_dev populated, do nothing.
	elsif ($self->{ll_dev}) {
	}
	# Otherwise we check the configuration file.
	else {
		my $conf = ZHive::Config->paths->gpg->config_dir() . $self->get_name() . ".json";
		if (! -e $conf) {
			$self->throw("get_ll_dev: " . $self->get_name() .
				" is not open and there is no config file! No way to determine ll_dev.");
		}

		my $json = read_json($conf);
		if (! defined($json->{ll_dev})) {
			$self->throw("Missing ll_dev from configuration file.");
		}

		$self->{ll_dev} = ZHive::Device::Disk->detect(path => $json->{ll_dev});
	}

	return $self->{ll_dev};
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM::LUKS - Manage a DM LUKS object


=head1 SYNOPSIS

    use ZHive::Device::Disk::DM::LUKS;


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item $luks->activate();

Unlock $luks as /dev/mapper/$luks->{name}-luks. Activates lower level
devices prior to attempt to unlock the volume.


=item $luks->deactivate();

Lock $luks and then deactivate the lower level devices.


=item $luks->resize($size);

Resize the lower level device and then $luks.


=item $luks->snapshot(%args);

Snapshot the lower level device of $luks.

Allowed arguments are:

=over 4

=item clone => 1

If specified, the key file is copied in addition to snapshotting the
lower level device.

=back

Other options will vary depending on what lower level device you are
working with. See perldoc for ZHive::Device::Disk::*


=item my $name = $luks->get_name();

Returns the name of $luks.


=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks and populates $luks->{ll_dev}.


=back

See L<ZHive::Device::Disk::DM> for more available methods
