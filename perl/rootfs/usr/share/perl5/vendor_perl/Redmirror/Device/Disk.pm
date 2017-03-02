use strict;
use warnings;

package Redmirror::Device::Disk;
use parent 'Redmirror::Object';

use Redmirror::Common qw/throw popen/;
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

sub new
{
	my ($class, %args) = @_;

	my $path = $args{dev};

	if (!defined($path)) {
		throw("dev must be defined when calling $class-\>new", \%args);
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
		elsif (! -e $path) {
			throw("$path does not exist.");
		}

		$major = _get_major($path);
		$minor = _get_minor($path);
	}

	$class = _detect_class($path, $major) if $class eq __PACKAGE__;

	return Redmirror::Object::new($class, %args, major => $major, minor => $minor);
}

sub get_path
{
	my $self = shift;
	
	return $self->{dev};
}

sub _get_major
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	return ($rdev >> 8) & 0xff;
}

sub _get_minor
{
	my $path = shift;

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);
	return (($rdev >> 12) & 0xffffff00) + ($rdev & 0xff);
}

sub _detect_class
{
	my $path = shift;
	my $major = shift;

	return 'Redmirror::Device::Disk::DRBD' if ($major == 147);

	if ($major == 253) {
		my $table = popen('dmsetup', 'table', $path);
		my @table = split(/ /, $table);

		return 'Redmirror::Device::Disk::DM::LUKS' if ($table[2] eq 'crypt');
		return 'Redmirror::Device::Disk::DM::LVM::LV::Thin' if ($table[2] eq 'thin');
		return 'Redmirror::Device::Disk::DM::LVM::LV' if ($table[2] eq 'linear');
	}

	return 'Redmirror::Device::Disk' if (-b $path);

	Fatal("$path is an unknown disk type.");
}

1;
