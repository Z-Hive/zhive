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

package Redmirror::Device::Disk;
use parent 'Redmirror::Device';

use strict;
use warnings;

use Redmirror::Common qw/popen popen3/;
use Redmirror::Exception;
use Redmirror::Date;
use Redmirror::Device::Disk::Removable;
use Redmirror::Device::Disk::DRBD;
use Redmirror::Device::Disk::DM::LUKS;
use Redmirror::Device::Disk::DM::LVM::LV;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;

use Sys::Hostname;
use POSIX;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		path	=> 'path_t',
		major	=> 'int_t'
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		minor	=> 'int_t'
	};
}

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

sub getsize64
{
	my $self = shift;

	my $path = $self->get_path();
	if (! -b $path) {
		$self->throw("$path is not a block device or does not exist.");
	}

	my $err = '';
	my $size;
	popen3([ qw/blockdev --getsize64/, $self->get_path() ], undef, \$size, \$err);
	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	chomp($size);
	return $size;
}

sub get_path
{
	my $self = shift;

	return $self->{path};
}

sub get_minor
{
	my $self = shift;

	$self->{minor} //= _get_minor($self->{path});

	return $self->{minor};
}

# Set the appropriate source.dev or source.file to the device path.
sub update_disk_path
{
	my $self = shift;

	my $path = $self->get_path();
	my $twig = $self->get_twig();

	my $source = $twig->first_child('source');
	if ($source) {
		if ($source->att('dev')) {
			$source->set_att('dev', $path);
		}
		elsif ($source->att('file')) {
			$source->set_att('file', $path);
		}
		else {
			throw("Twig has no 'dev' nor 'file' attribute in <source>, cannot update path", data => $source);
		}
	}
	else {
		throw("Twig has no source, cannot update path", data => $twig);
	}

	return $path;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _get_twig_path
{
	my $twig = shift;

	my $path;
	my $source = $twig->first_child('source');
	if ($source) {
		$path = $source->att('dev');
		$path //= $source->att('file');
	}

	return $path;
}

sub _get_major
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	if (defined($rdev)) {
		return ($rdev >> 8) & 0xff;
	}
	else {
		return undef;
	}
}

sub _get_minor
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	if (defined($rdev)) {
		return (($rdev >> 12) & 0xffffff00) + ($rdev & 0xff);
	}
	else {
		return undef;
	}
}

# TODO: Caching could be implemented for both lvs and dmsetup since both will return
# all volumes at once.
sub _detect_class
{
	my %args = @_;

	$args{disk_type} //= 'disk';

	return 'Redmirror::Device::Disk::Removable' if ($args{disk_type} eq 'cdrom' || $args{disk_type} eq 'floppy');
	return 'Redmirror::Device::Disk::DRBD' if (defined($args{major}) && $args{major} == 147);

	# If major is undefined, then guess to see if this is LVM.
	if (! defined($args{major})) {
		if (! defined($args{path})) {
			throw("Redmirror::Device::Disk::_detect_class: Missing required argument path.");
		}

		if ($args{path} =~ m!^/dev/drbd!) {
			return 'Redmirror::Device::Disk::DRBD';
		}
		elsif ($args{path} =~ m!^/+dev/+[^/]+/+[^/]+$!) {
			$args{major} = 253;
		}
		else {
			throw("Redmirror::Device::Disk::_detect_class: '$args{path}' does not exist.");
		}
	}

	if ($args{major} == 253) {
		if (! -b $args{path} && $args{path} =~ m!/mapper/.*-luks$!) {
			return 'Redmirror::Device::Disk::DM::LUKS';
		}

		# TODO: dmsetup table could be optimized by directly calling
		# ioctl(DM_TABLE_STATUS) on /dev/mapper/control
		my $table = popen('dmsetup', 'table', $args{path});
		my @table;
		if (($? >> 8) == 0) {
			@table = split(/ /, $table);
		}

		if (defined($table[2])) {
			return 'Redmirror::Device::Disk::DM::LVM::LV::Thin' if ($table[2] eq 'thin');
			return 'Redmirror::Device::Disk::DM::LVM::LV::Thinpool' if ($table[2] eq 'thin-pool');
			return 'Redmirror::Device::Disk::DM::LUKS' if ($table[2] eq 'crypt');
			return 'Redmirror::Device::Disk::DM::LVM::LV' if ($table[2] eq 'linear');
		}
		else {
			return Redmirror::Device::Disk::DM::LVM::detect_class($args{path});
		}
	}

	return 'Redmirror::Device::Disk' if (-b $args{path});

	throw("$args{path} is an unknown disk type.");
}

#################################################################################
#### Methods that do not belong here ############################################
#################################################################################

sub _snapshot_name
{
	my %args = @_;

	throw("Redmirror::Device::Disk::_snapshot_name: 'name' must be specified") unless defined $args{name};

	$args{date} //= Redmirror::Date->new();
	$args{tag} //= 'manual';

	return "$args{date}_$args{tag}_$args{name}";
}

sub _snapshot_name_valid
{
	my $snap_name = shift;
	return $snap_name =~ m/^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2}_[a-zA-Z0-9-]+_[a-zA-Z0-9_.-]+$/;
}

sub _snapshot_name_parse
{
	my $snap_name = shift;

	my ($date, $time, $tag, @name) = split ('_', $snap_name);
	my $name = join('_', @name);
	
	$date = Redmirror::Date->new(date => "${date}_$time");

	if (!defined($name) || !length($name)) {
		throw("Invalid snapshot name: $snap_name");
	}
	if (!defined($tag) || !length($tag)) {
		throw("Invalid snapshot tag: $snap_name");
	}

	return ($date, $tag, $name);
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub detect
{
	my ($class, %args) = @_;

	my $disk_type;
	if ($args{twig}) {
		$disk_type = $args{twig}->att('device');

		my $path = _get_twig_path($args{twig});
		if (defined($args{path}) && $args{path} ne $path) {
			throw("Path and XML::Twig were passed to detect, but the path from the XML does not match the path passed: $path != $args{path}");
		}

		$args{path} = $path;
	}

	# If $args{path} is defined, see if it's a block device and get the major/minor.
	if (! defined($args{major}) && defined($args{path}) && -b $args{path}) {
		$args{major} = _get_major($args{path});
		$args{minor} = _get_minor($args{path});
	}

	$class = _detect_class(%args, disk_type => $disk_type);

	return undef unless $class;
	return $class->new(%args);
}

sub pre_attach
{
	my ($self, $vm) = @_;

	if (defined($self->get_twig())) {
		if (!$self->get_twig_attr('disk.target.dev')) {
			my $next_letter = $vm->get_next_disk_letter($self->get_twig_attr('disk.target.bus'));
			$self->set_twig_attr('disk.target.dev' => $next_letter);
		}
	}

	return $self->SUPER::pre_attach($vm);
}

################################################################################
### Overloadable Methods #######################################################
################################################################################

sub get_name
{
	my $self = shift;

	return $self->{name} if $self->{name};

	my $path = $self->get_path();
	if (! defined($path)) {
		$self->throw("get_name: Name and path are undefined.");
	}

	$path =~ s!.*/!!; # basename

	return $path;
}

sub get_hosts
{
	my $self = shift;

	my %hosts;
	my $ll_dev = $self->get_ll_dev();
	if ($ll_dev) {
		my @ll_dev_hosts = $ll_dev->get_hosts();
		$hosts{$_}++ foreach @ll_dev_hosts;
	}

	$hosts{hostname()}++ if (! keys(%hosts));

	return keys(%hosts);
}

# TODO: Fall back to /sys/block/*/slaves/*/dev
sub get_ll_dev
{
	my $self = shift;

	$self->throw("get_ll_dev returns a single lower level device.") if wantarray;
	return undef;
}

# The default case tries to get the ll_dev of whatever device is $self and calls its ll_dev_snapshot.
sub ll_dev_snapshot
{
	my ($self, @args) = @_;

	my $ll_dev = $self->get_ll_dev();

	if (!defined($ll_dev)) {
		return undef;
	}

	return $ll_dev->ll_dev_snapshot(@args);
}

sub snapshot
{
	my ($self, %args) = @_;

	if ($args{clone}) {
		$self->throw("Clone is unsupported");
	}

	my $ll_dev = $self->get_ll_dev();

	if (!defined($ll_dev)) {
		$self->throw("Failed to find lower level device, cannot snapshot.");
	}

	return $ll_dev->snapshot(%args);
}

sub clone
{
	my ($self, @args) = @_;

	return $self->snapshot(@args, clone => 1);
}

sub activate
{
	my ($self, @args) = @_;
	return 1;
}

sub deactivate
{
	my ($self, @args) = @_;
	return 1;
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk - Manage disk objects


=head1 SYNOPSIS

    use Redmirror::Device::Disk;

    $disk = Redmirror::Device::Disk->detect($path);
    $disk->getsize64();


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $disk = Redmirror::Device::Disk->detect(I<%opts>);

Detects the class of given arguments and returns appropriate disk object.

Allowed arguments are:

=over 4

=item major => I<major>

Device major

=item minor => I<minor>

Device minor

=item path => I<path>

Device path

=back


=item my $path = $disk->get_path();

Returns the path of $disk.


=item my $name = $disk->get_name();

Returns the name of $disk.


=item my $size = $disk->getsize64();

Returns the size (in bytes) of $disk.


=item my $minor = $disk->get_minor();

Returns the minor of $disk.


=item $disk->update_disk_path();

Updates the disk path set in the twig of $disk to the one configured in
the object.


=item my $host = $disk->get_hosts();

Returns the host of $disk. This function is intended to be overloaded
by child objects with multiple hosts.


=item my $ll_dev = $disk->get_ll_dev();

Returns lower level device of $disk. This function is only useful for
disk objects that have a lower level device, such as DRBD and LUKS.


=item $disk->ll_dev_snapshot(I<@args>);

Snapshots $disk's lower level device, if one can be found, otherwise
returns undef. For arguments, see the snapshot method in the class of
$disk's lower level device.


=item my $clone = $disk->clone(I<@args>);

Clone $disk into a new L<Redmirror::Device::Disk>::* of the same
time. For arguments, see the snapshot method in the class of
$disk's lower level device.


=item $disk->activate();

For Disks with the concept of active/inactive, this method will activate
the disk.


=item $disk->deactivate();

For Disks with the concept of active/inactive, this method will deactivate
the disk.


=item $disk->pre_attach(I<$vm>);

Get the next disk letter for $disk for the purpose of attaching it
to I<$vm>.

=back
