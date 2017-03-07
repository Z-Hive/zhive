use strict;
use warnings;

package Redmirror::Device::Disk;
use parent 'Redmirror::Object';

use Redmirror::Common qw/throw popen Error Fatal/;
use Redmirror::Device::Disk::File;
use Redmirror::Device::Disk::DRBD;
use Redmirror::Device::Disk::DM::LUKS;
use Redmirror::Device::Disk::DM::LVM::LV;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		dev		=> 'path_t',
		major	=> 'int_t',
		minor	=> 'int_t'
	};
}

sub detect
{
	my %args = @_;

	my $path = $args{dev};

	if (!defined($path)) {
		throw("dev must be defined.", \%args);
	}

	my ($major, $minor) = @args{qw/major minor/};

	# Minor may be undef, such as in the case of deactivated LVM volumes.
	# However, major must always be defined. If it is not defined, then
	# $args{dev} must define the path to the block device. Since in that case
	# the device exists, get the minor at the same time.
	if (!defined($major)) {
		if (-e $path && ! -b $path) {
			throw("$path is not a block device.");
		}

		$major = _get_major($path);
		$minor = _get_minor($path);
	}

	my $class = _detect_class($path, $major);

	return $class->new(%args, major => $major, minor => $minor);
}

sub get_path
{
	my $self = shift;
	
	return $self->{dev};
}

# TODO: Fall back to /sys/block/*/slaves/*/dev
sub get_ll_dev
{
	my $self = shift;

	return undef;
}

sub _get_major
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	return undef unless $rdev;
	return ($rdev >> 8) & 0xff;
}

sub _get_minor
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	return undef unless $rdev;
	return (($rdev >> 12) & 0xffffff00) + ($rdev & 0xff);
}

sub _detect_class
{
	my $path = shift;
	my $major = shift;

	# If major is undefined, then guess to see if this is LVM.
	# TODO: Query lvs for the path. Return LV::Thin as appropriate.
	if (!defined($major) && ! -e $path && $path =~ m!(/+dev/+[^/]+)/! && -d $1) {
		$major = 253;
	}

	return 'Redmirror::Device::Disk::DRBD' if ($major == 147);

	if ($major == 253) {
		# TODO: dmsetup table could be optimized by caching or directly calling
		# ioctl(DM_TABLE_STATUS) on /dev/mapper/control
		my $table = popen('dmsetup', 'table', $path);
		my @table = split(/ /, $table);

		return 'Redmirror::Device::Disk::DM::LVM::LV::Thin' if ($table[2] eq 'thin');
		return 'Redmirror::Device::Disk::DM::LVM::LV' if ($table[2] eq 'linear');
		return 'Redmirror::Device::Disk::DM::LUKS' if ($table[2] eq 'crypt');
	}

	return 'Redmirror::Device::Disk' if (-b $path);

	Fatal("$path is an unknown disk type.");
}

1;
