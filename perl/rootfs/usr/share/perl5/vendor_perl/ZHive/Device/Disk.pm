# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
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

package ZHive::Device::Disk;
use parent 'ZHive::Device';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common qw(popen popen3);
use ZHive::Exception;
use ZHive::Date;
use ZHive::Device::Disk::VOID;
use ZHive::Device::Disk::Partition;
use ZHive::Device::Disk::Removable;
use ZHive::Device::Disk::DRBD;
use ZHive::Device::Disk::DRBD::Snapshot;
use ZHive::Device::Disk::DM;
use ZHive::Device::Disk::DM::LUKS;
use ZHive::Device::Disk::DM::LUKS::Snapshot;
use ZHive::Device::Disk::ZVM;
use ZHive::Device::Disk::LVM::PV;
use ZHive::Device::Disk::LVM::VG;
use ZHive::Device::Disk::LVM::LV;
use ZHive::Device::Disk::LVM::LV::Thin;
use ZHive::Device::Disk::LVM::LV::Thin::Snapshot;

use Sys::Hostname;
use POSIX;

################################################################################
### ZHive Internal Methods #####################################################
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

	my $err;
	my $size;
	popen3([ qw/blockdev --getsize64/, $self->get_path() ], undef, \$size, \$err);
	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	chomp($size);
	return $size;
}

sub getsz
{
	my $self = shift;

	my $path = $self->get_path();
	if (! -b $path) {
		$self->throw("$path is not a block device or does not exist.");
	}

	my $err;
	my $size;
	popen3([ qw/blockdev --getsz/, $self->get_path() ], undef, \$size, \$err);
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

sub _detect_path
{
	my %args = @_;

	return undef unless defined $args{major} ;

	# Detect device paths for device mapper targets. This will extend to other
	# possible majors in the future.
	# TODO: Parse /proc/devices to get device majors
	# because some may have multiple majors such as DM.
	if ($args{major} >= 243) {
		if (! defined($args{major}) || ! defined($args{minor})) {
			throw("You must specific both a major and a minor");
		}

		my $mapper_name = ZHive::Device::Disk::DM::get_mapper_name($args{major}, $args{minor});

		return "/dev/mapper/$mapper_name";
	}

	return undef;
}

sub detect_class
{
	throw("ZHive::Device::Disk->detect_class() not yet implemented.");
}

# TODO: Caching could be implemented for both lvs and dmsetup since both will return
# all volumes at once.
# TODO: Parse /proc/devices to get device majors because some
# may have multiple majors such as DM.
sub _detect_class
{
	my %args = @_;

	$args{_disk_type} //= 'disk';

	return 'ZHive::Device::Disk::Removable' if ($args{_disk_type} eq 'cdrom' || $args{_disk_type} eq 'floppy');
	return 'ZHive::Device::Disk::DRBD' if (defined($args{major}) && $args{major} == 147);

	my $maybe_dm;

	# If major is undefined, then guess to see if this is LVM.
	if (! defined($args{major})) {
		if (! defined($args{path})) {
			throw("ZHive::Device::Disk::_detect_class: Missing required argument path.");
		}

		if ($args{path} =~ m!^/dev/drbd!) {
			my $name = $args{path};
			$name =~ s!^.*/!!;
			if (ZHive::Device::Disk::_snapshot_name_valid($name)) {
				return 'ZHive::Device::Disk::DRBD::Snapshot';
			}

			return 'ZHive::Device::Disk::DRBD';
		}
		elsif ($args{path} =~ m!^/+dev/+[^/]+/+[^/]+$!) {
			$maybe_dm = 1;
		}
		else {
			throw("ZHive::Device::Disk::_detect_class: '$args{path}' does not exist.");
		}
	}

	my $class;
	if ($maybe_dm || $args{major} >= 243) {
		# This if is the job of ZVM and would return ZHive::Device::Disk::ZVM::LUKS
		# with a parent of ZHive::Device::Disk::DM::crypt
		if ($args{path} =~ m!/mapper/.*-luks$!) {
			my $name = $args{path};
			$name =~ s!^.*/!!;
			if (ZHive::Device::Disk::_snapshot_name_valid($name)) {
				return 'ZHive::Device::Disk::DM::LUKS::Snapshot';
			}

			return 'ZHive::Device::Disk::DM::LUKS';
		}

		$class //= ZHive::Device::Disk::ZVM->detect_class(%args);
		# Move out of DM
		$class //= ZHive::Device::Disk::LVM->detect_class(%args);
		$class //= ZHive::Device::Disk::DM->detect_class(%args);
	}

	$class //= 'ZHive::Device::Disk';

	return $class;
}

#################################################################################
#### Methods that do not belong here ############################################
#################################################################################

sub _snapshot_name
{
	my %args = @_;

	throw("ZHive::Device::Disk::_snapshot_name: 'name' must be specified") unless defined $args{name};

	$args{date} //= ZHive::Date->new();
	$args{tag} //= 'manual';

	return "$args{date}_$args{tag}_$args{name}";
}

sub _snapshot_name_split
{
	my $snap_name = shift;
	
	my ($date, $time, $tag, @name) = split ('_', $snap_name);
	my $name = join('_', @name);

	$date //= '';
	$time //= '';

	$date = "${date}_$time";

	return ($date, $tag, $name);
}

sub _snapshot_name_valid
{
	my $snap_name = shift;

	our $types //= ZHive::Object::class_var_types();

	my ($date, $tag, $name) = _snapshot_name_split($snap_name);

	return defined($date) && defined($tag) && defined($name)
		&& $date =~ m/$types->{snapshot_date_t}/
		&& $tag =~ m/$types->{snapshot_tag_t}/
		&& $name =~ m/$types->{name_t}/;
}

sub _snapshot_name_parse
{
	my $snap_name = shift;

	if (! _snapshot_name_valid($snap_name)) {
		throw("Cannot parse invalid snapshot name $snap_name.");
	}

	my ($date, $tag, $name) = _snapshot_name_split($snap_name);

	$date = ZHive::Date->new(date => $date);

	return ($date, $tag, $name);
}

sub _snapshot_name_match
{
	my @matches = map { _snapshot_name(%$_) } _snapshot_name_match_hashref(@_);

	if (wantarray) {
		return @matches;
	}
	elsif (@matches > 1) {
		throw("_snapshot_name_match: More than one match found but caller expected single result.");
	}

	return $matches[0];
}

sub _snapshot_name_match_hashref
{
	my ($opts, @strings) = @_;

	my @matches;
	foreach my $s (@strings) {
		my ($date, $tag, $name);

		try {
			($date, $tag, $name) = ZHive::Device::Disk::_snapshot_name_parse($s);
		};

		next if $@;

		my $match = 1;

		$match = 0 if (defined($opts->{date}) && ! $date->begins_with($opts->{date}));
		$match = 0 if (defined($opts->{tag}) && $opts->{tag} ne $tag);
		$match = 0 if (defined($opts->{name}) && $opts->{name} ne $name);

		$match = 0 if (defined($opts->{date_min}) && $date lt $opts->{date_min});
		$match = 0 if (defined($opts->{date_max}) && $date gt $opts->{date_max});

		if ($match) {
			push(@matches, { date => $date, tag => $tag, name => $name });
		}
	}

	if (wantarray) {
		return @matches;
	}
	elsif (@matches > 1) {
		throw("_snapshot_name_match: More than one match found but caller expected single result.");
	}

	return $matches[0] if @matches;
	return ();
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub detect
{
	my ($class, %args) = @_;

	my $_disk_type;

	if ($args{major_minor}) {
		($args{major}, $args{minor}) = split(/:/, $args{major_minor});
		delete($args{major_minor});
	}

	# If twig is passed, it must represent a libvirt disk XML definition.
	if ($args{twig}) {
		$_disk_type = $args{twig}->att('device');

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

	if (! defined($args{path})) {
		$args{path} = _detect_path(%args);
	}

	$class = _detect_class(%args, _disk_type => $_disk_type);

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

sub in_use
{
	require Cwd;
	require File::Glob;

	my $self = shift;

	my $path = $self->get_path();
	if (! -b $path) {
		return 0;
	}

	my $dev = Cwd::abs_path($path);
	my @links = File::Glob::bsd_glob("/proc/[0-9]*/fd/[0-9]*");
	foreach my $link (@links) {
		if (-e $link && Cwd::abs_path($link) eq $dev) {
			my $pid = $link;
			$pid =~ s!^/proc/!!;
			$pid =~ s!/.*$!!;
			return $pid;
		}
	}

	return 0;
}

sub holders
{
	require Cwd;

	my $self = shift;

	my $name = Cwd::abs_path($self->get_path());
	$name =~ s!^/.*/!!; # Strip the path

	my $holders_dir = "/sys/block/$name/holders";
	if (! -d $holders_dir) {
		return ();
	}

	opendir(my $dh, $holders_dir);
	my @holders = grep { /^[^.]/ } readdir($dh);
	close($dh);

	return @holders;
}

sub partition
{
	require File::Glob;

	my ($self, $opts, $partitions) = @_;

	if (ref($opts) eq 'ARRAY') {
		$partitions = $opts;
		$opts = {};
	}

	if (ref($partitions) ne 'ARRAY') {
		$self->throw("Partitions is not an array.", data => $partitions);
	}

	$opts->{type} //= 'msdos';
	$opts->{unit} //= 'MiB';

	if ($opts->{unit} !~ m!^(s|B|kB|MB|MiB|GB|GiB)$!) {
		$self->throw("Invalid unit '$opts->{unit}'. Supported units are s (sectors), B (bytes), " .
			"kB (kilabytes), MB (megabytes), MiB (mebibyte), GB (gigabyte), and GiB (gibibyte).");
	}

	if ($opts->{type} ne 'msdos' && $opts->{type} ne 'gpt') {
		$self->throw("Invalid partition table type '$opts->{type}'. Supported types are msdos and gpt");
	}

	my $path = $self->get_path();
	my $dev_name = $path;
	$dev_name =~ s!^/.*/!!;

	if (! $opts->{force}) {
		my @parts = File::Glob::bsd_glob("/sys/block/$dev_name/${dev_name}[0-9]*");
		if (@parts) {
			$self->throw("$path is already partitioned. Use { force => 1 } if you wish to overwrite.");
		}
	}

	if (! @$partitions) {
		$self->throw("You must specify at least one partition.");
	}

	if (! $partitions->[0]->{start}) {
		$self->throw("You must specify the start of the first partition.");
	}

	my $start_offset_mb = $partitions->[0]->{start};
	my $offset = $start_offset_mb;
	my $parted = "parted $path --script unit $opts->{unit} mklabel $opts->{type}";

	my $part_num = 1;
	foreach my $part (@$partitions) {
		$part->{type} //= 'primary';

		if ($offset < 0) {
			$self->throw("Only the last partition can be specified without a size.");
		}

		$part->{start} //= $offset;

		if ($part->{size}) {
			$offset += $part->{size};
			$part->{end} = $offset;
		}
		else {
			# Get size of disk since one wasn't specified and we assume the rest of the disk.
			my $out = popen('parted', $path, 'unit', $opts->{unit}, qw(print free --machine));
			if ($out =~ m!\n$path:(\d+)\w+:!s) {
				$part->{end} = $1 - 1;
			}
			else {
				$self->throw("Unable to parse size of disk.", data => $out);
			}

			$part->{size} = '';
			$offset = -1;
		}

		$parted .= " mkpart $part->{type} $part->{start} $part->{end}";
		if ($part->{bootable}) {
			$parted .= " set $part_num boot on";
		}

		$part_num++;
	}

	my ($out, $err);
	popen3([ split(' ', $parted) ], undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$self->throw("Failed to partition disk: $err");
	}

	my @parts;
	for (my $i = 1; $i < $part_num; $i++) {
		push(@parts, ZHive::Device::Disk::Partition->new(path => "$path$i"));
	}

	return @parts;
}

sub resize_part
{
	my ($self, $num, $offset) = @_;

	if (! defined($num)) {
		$self->throw("Missing required argument \$num");
	}

	my @parts = $self->get_partitions();
	if ($num != scalar(@parts)) {
		$self->throw("You cannot resize a partion unless it is the last partition on the disk.");
	}

	my $part = $parts[$num-1];
	my $current_offset = $part->get_end_offset();

	if (defined($offset) && $offset < $current_offset) {
		$self->throw("Specified offset smaller than current offset. Aborting");
	}

	if (! defined($offset)) {
		$offset = int($self->getsize64() / 1024 / 1024) - 1;
	}

	if ($current_offset == $offset) {
		return 1;
	}

	if ($offset < $current_offset) {
		$self->throw("Calculated offset smaller than current offset. Aborting");
	}

	my $path = $self->get_path();
	my $part_info = $part->get_part_info();

	my ($out, $err);
	if ($part_info->{type} && $part_info->{type} eq 'gpt') {
		popen3([ qw!sgdisk --move-second-header!, $path ], undef, $out, $err);
		if (($? >> 8) != 0) {
			$self->throw("Failed to move second header on GPT partition: $err");
		}
	}

	system(qw!udevadm settle --timeout=10!);

	popen3([ "parted", $path, qw!--script unit MiB resizepart!, $num, $offset ],
		undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$self->throw("Failed to resize partition $num on $path: $err");
	}
}

sub get_partitions
{
	my $self = shift;

	my @parts;
	my $path = $self->get_path();

	my $out = popen(qw!parted --machine!, $path, qw!unit MiB print!);
	foreach my $line (split("\n", $out)) {
		if ($line =~ m!^(\d+):[0-9.]+MiB:!) {
			push(@parts, ZHive::Device::Disk::Partition->new(path => "$path$1"));
		}
	}

	return @parts;
}

sub mkfs
{
	my ($self, %opts) = @_;

	my %supported_fs = (
		btrfs	=> 1,
		ext3	=> 1,
		ext4	=> 1,
		xfs		=> 1,
	);

	if (! $opts{type}) {
		$self->throw("Missing required argument type.");
	}

	if (! $supported_fs{$opts{type}}) {
		$self->throw("Unsupported filesystem '$opts{type}'.");
	}

	my $out;
	my @features;
	if ($opts{type} eq 'ext3' || $opts{type} eq 'ext4') {
		if ($opts{features}) {
			if (ref($opts{features}) ne 'ARRAY') {
				$self->throw("features is not an array.", data => \%opts);
			}

			@features = ( '-O', join(",", @{ $opts{features} }));
		}
	}

	$out = popen("mkfs.$opts{type}", @features, $self->get_path());
	if (($? >> 8) != 0) {
		$self->throw("Failed to format disk: $out");
	}

	return 1;
}

################################################################################
### Overloadable Methods #######################################################
################################################################################

sub add_from_snapshot
{
	my ($class, $opts, $new_name) = @_;

	my @snapshots = $class->list(snap_date => $opts->{date}, snap_tag => $opts->{tag}, snap_name => $opts->{name});

	if (scalar(@snapshots) > 1) {
		throw("Found multiple snapshots with the same date, tag, and name: " . join(' ', map { $_->get_path() } @snapshots), data => \@snapshots);
	}

	my $snapshot = $snapshots[0];

	return $snapshot->snapshot(name => $new_name);
}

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

sub get_config
{
	my $self = shift;

	return undef;
}

# TODO: Fall back to /sys/block/*/slaves/*/dev
sub get_ll_dev
{
	my $self = shift;

	$self->throw("get_ll_dev returns a single lower level device.") if wantarray;
	return undef;
}

sub get_snapshot_path
{
	my %opts = @_;

	my $path = $opts{path};
	my $name = $path;
	$name =~ s!.*/!!;
	$path =~ s!$name$!!;

	my $snap_name = _snapshot_name(
		date => $opts{date}, tag => $opts{tag}, name => $name);

	return "$path$snap_name";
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

sub supports_snapshot
{
	my $self = shift;

	# Delegate to the lower level device. Classes that snapshot natively
	# (e.g. LVM::LV::Thin) override this to return 1 directly.
	my $ll_dev = eval { $self->get_ll_dev() };
	return 0 unless $ll_dev;
	return $ll_dev->supports_snapshot();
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

sub is_active
{
	my $self = shift;

	return (-b $self->get_path());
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

ZHive::Device::Disk - Manage disk objects


=head1 SYNOPSIS

    use ZHive::Device::Disk;

    $disk = ZHive::Device::Disk->detect($path);
    $disk->getsize64();


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $disk = ZHive::Device::Disk->detect(I<%opts>);

Detects the class of given arguments and returns appropriate disk object.

Allowed arguments are:

=over 4

=item B<major> I<major>

Device major

=item B<minor> I<minor>

Device minor

=item B<path> I<path>

Device path

=item B<twig> I<twig_ref>

If twig is passed, it must represent a libvirt disk XML definition. This
is used to infer _disk_type if not passed.

=item B<dm_table> I<table>

An array ref to the result of dm_table() (optional)

=back


=item my $size = $disk->getsize64();

Returns the size of $disk in bytes.


=item my $size = $disk->getsz();

Returns the size of $disk in 512-byte sectors.


=item my $path = $disk->get_path();

Returns the path of $disk.


=item my $disk = $class->add_from_snapshot(I<$opts>, I<$new_name>);

Returns a disk of type $class snapshot from parameters provided by
I<$opts> and I<$new_name>. Some classes may overload this function and
add parameters, so check perldoc for the class for which you wish to
call this.

Required arguments:

=over 4

=item B<date> I<date>

ZHive::Date object of the snapshot's date

=item B<tag> I<tag>

Tag of the snapshot

=item B<name> I<name>

Name of the snapshot, excluding date and tag

=back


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


=item my $config = $disk->get_config();

A stub function that returns undef. If the disk object has a config,
get_config() will be implemented in the class.


=item my $ll_dev = $disk->get_ll_dev();

Returns lower level device of $disk. This function is only useful for
disk objects that have a lower level device, such as DRBD and LUKS.


=item my $snap_path = ZHive::Device::Disk::get_snapshot_path(I<%opts>);

Returns the <date>_<tag>_<name> formatted path provided the supplied path.

Options:

=over 4

=item B<path> I<path>

The original path

=item B<date> I<date>

A ZHive::Date object

=item B<tag> I<tag>

Tag of the snapshot

=back


=item my $is_in_use = $disk->in_use();

Returns 1 if $disk is in use, otherwise returns 0.


=item my @holders = $disk->holders();

Returns a list of devices holding $disk.


=item my @partitions = $disk->partition(I<$opts>, I<$partitions>);

Creates partitions on $disk and returns an array of
ZHive::Device::Disk::Partition objects. $partitions is an array ref
of hashrefs.

Options:

=over 4

=item B<type> I<type>

Type of partition. Defaults to msdos.

=item B<unit> I<unit>

The units to be used when sizing each partition. Defaults to MiB.

=item B<force> I<0>|I<1>

Force creation of partitions even if $disk is currently
partitioned. Defaults to 0.

=back

Partition Options:

=over 4

=item B<type> I<type>

Type of the partition. Defaults to primary.

=item B<start> I<start>

Start offset of the partition

=item B<size> I<size>

Size of the partition

=item B<end> I<end>

End offset of the partition

=item B<bootable> I<0>|I<1>

Flag the partition as bootable. Defaults to 0.

=back


=item $disk->resize_part(I<$partnum>[, I<$offset>]);

Resize partition I<$partnum>. If I<$offset> is not specified, all
available space will be used. If I<$partnum> is not the last partition
on $disk, resize_part() will throw.


=item $disk->ll_dev_snapshot(I<@args>);

Snapshots $disk's lower level device, if one can be found, otherwise
returns undef. For arguments, see the snapshot method in the class of
$disk's lower level device.


=item my @partitions = $disk->get_partitions();

Returns the list of partitions as ZHive::Device::Disk::Partition objects.


=item $disk->mkfs(I<%opts>);

Format $disk given the provided options.

Options:

=over 4

=item B<type> I<ext3>|I<ext4>|I<xfs>|I<btrfs>

Filesystem type

=item B<features> I<features>

An arrayref of features to pass to mkfs. Currently on ext3 and ext4
support this option. See documentation of the filesystem you wish to
use for supported features.

=back


=item my $bool = $disk->supports_snapshot();

Returns 1 if $disk supports snapshotting, 0 otherwise. The default
implementation delegates to the lower level device; if no lower level
device exists or it does not support snapshotting, returns 0. Classes
that snapshot natively (e.g. L<ZHive::Device::Disk::LVM::LV::Thin>)
override this to return 1 directly.


=item my $snapshot = $disk->snapshot(I<%args>);

ZHive::Device::Disk does not support snapshotting, so this function
calls snapshot() on its ll_dev and returns the result.


=item my $clone = $disk->clone(I<@args>);

Clone $disk into a new L<ZHive::Device::Disk>::* of the same
type. For arguments, see the snapshot method in the class of
$disk's lower level device.


=item my $is_active = $disk->is_active();

returns 1 if $disk is active, otherwise returns 0.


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

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut
