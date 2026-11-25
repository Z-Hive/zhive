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

package ZHive::Device::Disk::ZVM::ThinPool;
use parent 'ZHive::Device::Disk::DM::Thinpool';

use strict;
use warnings;

no warnings 'redefine';

use POSIX;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk::ZVM;
use ZHive::Device::Disk::ZVM::Thin;
use ZHive::Device::Disk::ZVM::Thin::Snapshot;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw();
}


################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		data_vol	=> 'zhive_disk_t',
		meta_vol	=> 'zhive_disk_t',
		blocksize	=> 'int_t'
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (defined($args{path})) {
		$args{name} = $args{path};
		$args{name} =~ s!^.+/!!g;
	}

	if (! defined($args{name})) {
		throw("You must provide either a name or a path.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($args{name});

	if (! keys(%$device)) {
		throw("Cannot find ZVM pool $args{name}");
	}

	my $dm_target_id = $device->{segments}[0]->{dm_target_id};
	if ($dm_target_id != $zvm->get_dm_target_id('thin-pool')) {
		throw("$args{name} is not a ZHive::Device::Disk::ZVM::ThinPool object.");
	}

	$args{meta_vol} = ZHive::Device::Disk::VOID->new(path => $device->{segments}[0]->{args}[0]);
	$args{data_vol} = ZHive::Device::Disk::VOID->new(path => $device->{segments}[0]->{args}[1]);
	$args{blocksize} = $device->{segments}[0]->{args}[2];
	$args{low_water_mark} = $device->{segments}[0]->{args}[3];
	$args{features} = ['skip_block_zeroing'];

	delete($args{id});

	return $class->SUPER::new(%args);
}

sub create
{
	my ($class, %args) = @_;

	if (! $args{name}) {
		throw("Missing required argument name.");
	}

	if (! ref($args{data_vol})) {
		$args{data_vol} = ZHive::Device::Disk::VOID->new(path => $args{data_vol});
	}

	if (! ref($args{meta_vol})) {
		$args{meta_vol} = ZHive::Device::Disk::VOID->new(path => $args{meta_vol});
	}

	# Validate that meta_vol and data_vol are block devices.
	if (ref($args{data_vol}) !~ m!^ZHive::Device::Disk!) {
		throw("data_vol must be a ZHive::Device::Disk object.");
	}
	if (ref($args{meta_vol}) !~ m!^ZHive::Device::Disk!) {
		throw("meta_vol must be a ZHive::Device::Disk object.");
	}

	# Convert chunksize to blocksize
	my $chunksize = delete($args{chunksize});
	if (defined($chunksize)) {
		$args{blocksize} = convert_to_unit($chunksize, 's');
	}

	$args{blocksize} //= 128;
	$args{low_water_mark} //= 0;
	$args{activate} //= 1;

	if ($args{blocksize} < 128 || $args{blocksize} > 2097152) {
		throw("chunksize must be between 64k and 1g.");
	}

	if ($args{blocksize} =~ m!\.! || $args{blocksize} % 128 != 0) {
		throw("chunksize must be a multiple of 64k.");
	}

	my $device_size = $args{data_vol}->getsize64();

	my %device = (
		name => $args{name},
		size => $device_size,
		type => 'dm',
		activate => $args{activate},
		meta => {
			next_dev_id => 1
		},
		segments => [
			{
				sector_start => 0,
				sector_end => $device_size >> 9,
				dm_target => 'thin-pool',
				args => [
					$args{meta_vol},
					$args{data_vol},
					$args{blocksize},
					$args{low_water_mark}
				]
			}
		]
	);

	my $zvm = ZHive::Device::Disk::ZVM->new();
	$zvm->begin($args{name});

	if ($zvm->insert_device(\%device)) {
		my $thinp = ZHive::Device::Disk::DM::Thinpool->new(
			name => 'zvm-' . $args{name},
			meta_vol => $args{meta_vol},
			data_vol => $args{data_vol},
			blocksize => $args{blocksize},
			features => ['skip_block_zeroing']
		);

		if ($thinp->create()) {
			$zvm->commit($args{name});
		}
		else {
			$zvm->rollback($args{name});
			throw("Failed to create thin-pool device");
		}
	}
	else {
		$zvm->rollback($args{name});
		throw("Failed to create database entry for $args{name}");
	}

	return $class->new(name => $args{name});
}

sub lvcreate
{
	my ($self, %args) = @_;

	if (! $self->is_active()) {
		$self->throw("Cannot create thin volume '$args{name}' since " . $self->get_path() . " is not active.");
	}

	$args{activate} //= 1;

	my $class = 'ZHive::Device::Disk::ZVM::Thin';
	if (! $args{activate}) {
		$class = 'ZHive::Device::Disk::ZVM::Thin::Snapshot';
	}

	if (! defined($args{name})) {
		$self->throw("Missing required argument 'name'.");
	}

	if ($self->get_lv_by_name({ quiet => 1 }, $args{name})) {
		$self->throw("ZVM device $args{name} already exists.");
	}

	if (! defined($args{size})) {
		$self->throw("Missing required argument 'size'.");
	}

	my ($size, $unit);
	if ($args{size} =~ m!(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$size = $1;
		$unit = $2;
	}
	$unit //= 'b';

	$size = convert_to_bytes($size, $unit);

	if ($size % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	my $done = 0;
	my $count = 0;
	do {
		my $dev_id = $self->get_next_dev_id();
		my $failed = 0;

		my %device = (
			name => $args{name},
			size => $size,
			type => 'dm',
			activate => $args{activate},
			segments => [
				{
					sector_start => 0,
					sector_end => $size >> 9,
					dm_target => 'thin',
					args => [
						$self,
						$dev_id
					]
				}
			]
		);

		my $from_snapshot = ($args{origin} && ref($args{origin}) eq 'ZHive::Device::Disk::ZVM::Thin') ? 1 : 0;
		if ($from_snapshot) {
			$device{meta}->{origin_id} = $args{origin}->get_dev_id();
		}

		my $zvm = ZHive::Device::Disk::ZVM->new();
		$zvm->begin($args{name});

		if ($zvm->insert_device(\%device)) {
			try {
				if ($from_snapshot) {
					$self->create_snap($dev_id, $args{origin}->get_dev_id());
				}
				else {
					$self->create_thin($dev_id);
				}
			};

			# If create_thin failed, we need to insert an orphan
			catch {
				my $error = $@;
				$zvm->rollback($args{name});

				if ($error =~ "failed: File exists") {
					$@ = '';
					$zvm->insert_device($self->_setup_orphan(\%device));
					$count++;
					$failed = 1;
				}
				else {
					throw("Failed to create thin: $error");
				}
			};

			if (! $failed) {
				$zvm->commit($args{name});
				$done = 1;
			}
		}
		else {
			$zvm->rollback($args{name});
			throw("Failed to create database entry for $args{name}");
		}
	} while (! $done && $count < 10);
	
	my $lv = $class->new(name => $args{name});

	$lv->activate(skip_update => 1) if $args{activate};

	return $lv;
}

sub lvsnapshot
{
	my ($self, %args) = @_;

	$args{activate} = (defined($args{name}) || $args{clone});

	if (! $args{origin}) {
		$self->throw("Cannot create snapshot with an origin.");
	}

	$args{size} = $args{origin}->get_size();

	if (! $args{name}) {
		$args{tag} //= 'manual';
		$args{activate} //= 0;
		$args{name} = ZHive::Device::Disk::_snapshot_name(%args, name => $args{origin}->get_name());
	}

	return $self->lvcreate(%args);
}

sub resize
{
	my ($self, $size) = @_;

	my $size_bytes;

	if ($size =~ m!(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$size_bytes = convert_to_bytes($1, $2 ? $2 : 'b');
	}

	if ($size_bytes % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	$self->SUPER::resize($size);

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($self->get_name());

	$device->{size} = $size_bytes;
	$device->{segments}[0]->{sector_end} = $size_bytes >> 9;

	$zvm->update_device($device);

	return 1;
}

sub resize_meta
{
	my ($self, $size) = @_;

	my $size_bytes;

	if ($size =~ m!(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$size_bytes = convert_to_bytes($1, $2 ? $2 : 'b');
	}

	if ($size_bytes % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	$self->SUPER::resize_meta($size);

	return 1;
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	if ($opts->{type} && lc($opts->{type}) ne 'zvm') {
		return ();
	}

	if (defined($filters{path})) {
		my $trimmed_paths = 0;

		foreach my $path (@{ $filters{path} }) {
			next unless $path =~ m!^(/dev/zvm/|\@all)!;
			my $name = $path;
			$name =~ s!.*/!!;
			push(@{ $filters{name} }, $name);
			$trimmed_paths++;
		}
		delete($filters{path});

		if (! $trimmed_paths) {
			return ();
		}
	}

	my $base_groupdir = ZHive::Config->paths->groups() . 'thinpool';

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my @pools = $zvm->get_devices_by_segment_type('thin-pool');
	my $pools = { map { $_->{name} => $_ } @pools };

	my $h;
	foreach my $filter (keys(%filters)) {
		$h->{$filter} = {
			input => [ keys(%{ { map { $pools->{$_}->{$filter} => 1 } keys(%$pools) } }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'ZVM ThinPool',
			%$opts,
			defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$pools)))) {
		my $pool = ZHive::Device::Disk::ZVM::ThinPool->new(name => $hash->{name});
		$pool->status();
		push(@ret, $pool);
	}

	if (wantarray) {
		return sort { $a->{name} cmp $b->{name} } @ret;
	}
	elsif (@ret > 1) {
		throw("More than one match found but caller expected single result.");
	}
	else {
		return $ret[0];
	}
}

sub lv_list
{
	my ($self, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	$opts->{type} = 'zvm';

	my %filters = @args;

	return ZHive->lv_list($opts, %filters, pool => [ $self->get_name() ]);
}

# Estimate pool data usage considering only active non-snapshot thin LVs.
# For each active LV with no origin, approximates physical pool consumption as
# (virtual size * data_percent / 100), then divides by pool size.
sub data_percent_excl_snapshots
{
	my $self = shift;

	my $pool_bytes = eval { $self->get_data_vol()->getsize64() };
	return '' unless $pool_bytes;

	my @thins;
	try {
		@thins = ZHive::Device::Disk::ZVM::Thin->list({ quiet => 1 }, pool => [$self->get_name()]);
	};
	catch {
		undef($@);
		return '';
	};

	my $used_bytes = 0;
	for my $thin (@thins) {
		my $status = $thin->status();
		next unless $status->{active};
		next if $status->{origin} ne '';
		next if $status->{data_percent} eq '';
		my $lv_bytes = eval { $thin->getsize64() };
		next unless $lv_bytes;
		$used_bytes += $lv_bytes * $status->{data_percent} / 100;
	}

	return sprintf('%.2f', $used_bytes / $pool_bytes * 100);
}

# 0 2097152 thin-pool 0 47/262144 20/16384 - rw no_discard_passdown queue_if_no_space
sub status
{
	my ($self, %opts) = @_;

	$opts{cache} //= 1;
	if ($opts{cache} && $self->{_status}) {
		return $self->{_status};
	}

	my %status;

	try {
		my $status = $self->dm_status();
		my @status = split(' ', $status);

		$status{active} = 1;

		my ($numerator, $demoniator) = split('/', $status[4]);
		$status{metadata_percent} = sprintf('%.2f', ($numerator / $demoniator) * 100);
		($numerator, $demoniator) = split('/', $status[5]);
		$status{data_percent} = sprintf('%.2f', ($numerator / $demoniator) * 100);
	};
	catch {
		undef($@);
		$status{active} = 0;
	};

	my $data_vol = $self->get_data_vol();
	my $meta_vol = $self->get_meta_vol();

	$status{lv_size} = eval { convert_from_bytes($data_vol->getsize64()) };
	$status{lv_metadata_size} = eval { convert_from_bytes($meta_vol->getsize64()) };

	$status{metadata_percent} //= '';
	$status{data_percent} //= '';
	$status{lv_size} //= '';
	$status{lv_metadata_size} //= '';

	$self->{_status} = \%status;

	return \%status;
}

sub get_mapper_name
{
	my $self = shift;

	return 'zvm-' . $self->get_name();
}

sub get_dm_name
{
	my $self = shift;

	return $self->get_mapper_name();
}

sub get_chunk_size
{
	my $self = shift;

	my @table = $self->dm_table();

	return $table[0]->[5] << 9;
}

sub get_meta_vol
{
	my $self = shift;

	return $self->{meta_vol};
}

sub get_data_vol
{
	my $self = shift;

	return $self->{data_vol};
}

sub get_path
{
	my $self = shift;

	$self->{path} //= '/dev/zvm/' . $self->get_name();

	return $self->{path};
}

sub get_lv_by_name
{
	my ($self, $h, $name) = @_;

	return ZHive::Device::Disk::ZVM::Thin->list($h,
		name => [ $name ],
		pool => [ $self->get_name() ]
	);
}

sub get_next_dev_id
{
	my $self = shift;

	my $zvm = ZHive::Device::Disk::ZVM->new();

	$zvm->begin();

	my $name = $self->get_name();
	my $meta = $zvm->get_device_meta($name);
	$zvm->increment_device_meta_value($name, 'next_dev_id');

	$zvm->commit();

	return $meta->{next_dev_id};
}

sub activate
{
	my $self = shift;

	return 1 if $self->is_active();

	$self->SUPER::activate();

	# Udev handles symlinking to /dev/zvm, so call udevadm settle to
	# be sure it's available.
	system('udevadm', 'settle', '--timeout=10', '--exit-if-exists=' . $self->get_path());

	return 1;
}

sub deactivate
{
	my $self = shift;

	my @volumes = ZHive::Device::Disk::ZVM::Thin->list(
		pool => [ $self->get_name() ],
		active => [ 1 ]
	);

	foreach my $volume (@volumes) {
		$volume->deactivate(skip_update => 1);
	}

	if ($self->is_active()) {
		$self->SUPER::deactivate();
	}

	return 1;
}

sub delete
{
	my $self = shift;

	my $meta_vol = $self->get_meta_vol();
	my $data_vol = $self->get_data_vol();

	$self->deactivate();

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my @devices = $zvm->get_dependant_devices($self->get_path());

	$zvm->begin();
	foreach my $device (@devices) {
		$zvm->delete_device($device->{name});
	}

	$zvm->delete_device($self->get_name());

	$zvm->commit();

	$data_vol->delete();
	$meta_vol->delete();

	return 1;
}

sub _setup_orphan 
{
	my ($self, $device) = @_;

	my $dev_id = $device->{segments}[0]->{args}[1];
	$device->{name} = strftime("%F_%H-%M-%S", localtime()) . "-orphan-$dev_id";
	$device->{activate} = 0;
	$device->{size} = 0;
	$device->{segments}[0]->{sector_end} = 0;

	return $device;
}


1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM::ThinPool - Manage device mapper thinpool objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::ThinPool;

    my $pools = ZHive::Device::Disk::ZVM::ThinPool->list(path => [$path]);

=head2 Parent

L<ZHive::Device::Disk::DM::Thinpool>


=head2 Methods

=over 4

=item my $pool = ZHive::Device::Disk::ZVM::ThinPool->create(I<%args>);

Create a L<ZHive::Device::Disk::ZVM::ThinPool> object based on the passed hash.

Hash format:

=over 4

=item B<name> I<name>

Name of I<$pool>

=item B<data_vol> I<object>

ZHive::Device::Disk* object to be used as the data disk for I<$pool>

=item B<meta_vol> I<object>

ZHive::Device::Disk* object to be used as the meta disk for I<$pool>

=item B<chunksize> I<int>[bskmg]

Chunksize of I<$pool>. Range is 64k to 1g. Default is 64k.

=item B<low_water_mark> I<int>

Lower water mark for I<$pool>. Defaults to 0.

=item B<activate> I<1>|I<0>

Whether or not I<$pool> should be activated. Defaults to 1.

=back


=item my $lv = $pool->lvcreate(I<%args>);

Create a L<ZHive::Device::Disk::ZVM::Thin> object.

Arguments:

=over 4

=item B<name> I<name>

Name of I<$lv>

=item B<size> I<size>[b|UNIT]

Size of I<$lv>. Unit defaults to b. The size in bytes must be divisibly
by 512.

=item B<activate> I<1>|I<0>

Whether or not I<$lv> should be activated. Defaults to 1.

=item B<origin> I<object>

If creating a snapshot, I<origin> is the L<ZHive::Device::Disk::ZVM::Thin>
from which to snapshot.

=back


=item my $lv = $pool->lvsnapshot(I<%args>);

Create a snapshot of a  L<ZHive::Device::Disk::ZVM::Thin> object.

Arguments:

=over 4

=item B<name> I<name>

Name of the snapshot

=item B<origin> I<object>

L<ZHive::Device::Disk::ZVM::Thin> object from which to snapshot

=item B<tag> I<tag>

If you do not specify name, you can instead specify a I<tag>. This will
create a snapshot in the format YYYY-mm-dd_HH-MM-SS_I<tag>_I<origin_name>

=item B<activate> I<1>|I<0>

Whether or not I<$lv> should be activated. Defaults to 1.

=back


=item $pool->resize(I<$size>);

Resize $pool to I<$size>. Unit defaults to bytes, format is
[+]I<int>[bBsSkKmMgGtTpPeE]. $I<size> in bytes needs to be divisible
by 512.


=item $pool->resize_meta(I<$size>);

Resize the metadata for $pool to I<$size>. Unit defaults to bytes,
format is [+]I<int>[bBsSkKmMgGtTpPeE]. $I<size> in bytes needs to be
divisible by 512.


=item my @pools = ZHive::Device::Disk::ZVM::ThinPool->list(I<%filters>);

Returns a list of L<ZHive::Device::Disk::ZVM::ThinPool>  objects

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> => [ 'I<name1>'[, 'I<name2>', ...] ]

Filters pools based on the array of names. Supports groups

=item B<path> => [ 'I</dev/zvm/name1>'[, 'I</dev/zvm/name2>', ...] ]

Filters pools based on the array of paths.

=back


=item my @lvs = $pool->lv_list(I<%filters>);

Returns a list of L<ZHive::Device::Disk::ZVM::Thin> objects that
belong to $pool

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> => [ 'I<name1>'[, 'I<name2>', ...] ]

Filters thin volumes based on the array of names. Supports groups

=item B<path> => [ 'I</dev/zvm/name1>'[, 'I</dev/zvm/name2>', ...] ]

Filters thin volumes based on the array of paths.

=back


=item my $pct = $pool->data_percent_excl_snapshots();

Estimates the Data% of $pool as if no snapshots existed. Lists active
non-snapshot thin LVs (identified by an empty C<origin> in their status)
and approximates physical pool consumption as C<lv_size * data_percent
/ 100> per LV. Returns the summed usage as a percentage of pool size,
or C<''> if pool size is unavailable.


=item my $mapper_name = $pool->get_mapper_name();

Returns the device mapper name of $pool.


=item my $mapper_name = $pool->get_dm_name();

Same as get_mapper_name().


=item my $chunksize = $pool->get_chunk_size();

Returns the chunksize of $pool.


=item my $status = $pool->status();

Returns a hashref of status information, including data and meta usage.


=item my $meta_vol = $pool->get_meta_vol();

Returns the meta volume ZHive::Disk object.


=item my $data_vol = $pool->get_data_vol();

Returns the data volume ZHive::Disk object.


=item my $path = $pool->get_path();

Returns the path of $pool


=item my $lv = $pool->get_lv_by_name(I<$name>);

Returns the L<ZHive::Device::Disk::ZVM::Thin> for I<$name> if it
exists, otherwise returns undef.


=item my $id = $pool->get_next_dev_id();

Returns the next available device ID


=item $pool->activate();

Activate $pool, including L<ZHive::Device::Disk::ZVM::Thin> volumes
that have their activate flag set.


=item $pool->deactivate();

Deactivate all L<ZHive::Device::Disk::ZVM::Thin> in $pool and then
deactivate $pool. Fails if any L<ZHive::Device::Disk::ZVM::Thin>
objects are in use.


=item $pool->delete();

Deactivates all L<ZHive::Device::Disk::ZVM::Thin> in $pool and then
deletes $pool. Fails if any L<ZHive::Device::Disk::ZVM::Thin> objects
are in use.

See L<ZHive::Device::Disk::DM::Thinpool> for more available methods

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
