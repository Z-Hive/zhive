use strict;
use warnings;

package Redmirror::Device::Disk;
use parent 'Redmirror::Object';

use Redmirror::Common;
use Redmirror::Device::Disk::File;
use Redmirror::Device::Disk::DRBD;
use Redmirror::Device::Disk::LUKS;
use Redmirror::Device::Disk::LVM::LV;
use Redmirror::Device::Disk::LVM::LV::Thin;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		dev		=> 'path_t',
	};
}

sub new
{
	my ($class, %args) = @_;

	if (!defined($args{dev})) {
		Fatal("dev must be defined when calling $class-\>new", \%args);
	}

	$class = _detect_class($args{dev});
	print STDERR $class;

	return Redmirror::Object::new($class, %args);
}

sub get_path
{
	my $self = shift;
	
	return $self->{dev};
}

sub _detect_class
{
	my $path = shift;

	return 'Redmirror::Device::Disk::File' if (-s $path);

	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($path);

	my $major = ($rdev >> 8) & 0xff;
	my $minor = (($rdev >> 12) & 0xffffff00) + ($rdev & 0xff);

	Debug($rdev, $major, $minor);

	return 'Redmirror::Device::Disk::DRBD' if ($major == 147);

	if ($major == 253) {
		my $table = popen('dmsetup', 'table', $path);
		my @table = split(/ /, $table);

		return 'Redmirror::Device::Disk::LUKS' if ($table[2] eq 'crypt');
		return 'Redmirror::Device::Disk::LVM::LV::Thin' if ($table[2] eq 'thin');
		return 'Redmirror::Device::Disk::LVM::LV' if ($table[2] eq 'linear');
	}

	return 'Redmirror::Device::Disk' if (-b $path);

	Fatal("$path is an unknown disk type.");
}

1;
