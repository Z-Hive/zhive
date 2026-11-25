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

package ZHive::Device::Disk::ZVM::Thin;
use parent 'ZHive::Device::Disk::DM::Thin';

use strict;
use warnings;

no warnings 'redefine';

use DBI;

use ZHive::Config;
use ZHive::Common;
use ZHive::Device::Disk;
use ZHive::Device::Disk::ZVM;
use ZHive::Device::Disk::ZVM::ThinPool;
use ZHive::Exception;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name		=> 'name_t',
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name		=> 'name_t',
		size		=> 'int_t',
		pool_vol	=> 'ZHive::Device::Disk::ZVM::ThinPool'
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
		throw("You must specify a path or name.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($args{name});

	if (! keys(%$device)) {
		throw("Cannot find ZVM thin device $args{name}");
	}

	my $dm_target_id = $device->{segments}[0]->{dm_target_id};
	if ($dm_target_id != $zvm->get_dm_target_id('thin')) {
		throw("$args{name} is not a ZHive::Device::Disk::ZVM::Thin object.");
	}

	$args{size} = $device->{size};
	$args{dev_id} = $device->{segments}[0]->{args}[1];

	return $class->SUPER::new(%args);
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_tag = delete($filters{snap_tag});
	my $snap_name = delete($filters{snap_name});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});

	my $check_snap = (
		defined($snap_date) ||
		defined($snap_date_min) ||
		defined($snap_date_max) ||
		defined($snap_tag) ||
		defined($snap_name)
	);

	my $base_groupdir = ZHive::Config->paths->groups() . 'thin';

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my @thins = $zvm->get_devices_by_segment_type('thin');

	my $thins;
	foreach my $thin (@thins) {
		$thin->{path} = '/dev/zvm/' . $thin->{name};

		my $name = $thin->{name};

		my @snapshot = eval { ZHive::Device::Disk::_snapshot_name_parse($name) };
		undef($@);

		if ($check_snap) {
			if (scalar(@snapshot) == 3) {
				my $match = ZHive::Device::Disk::_snapshot_name_match({
						date => $snap_date,
						tag => $snap_tag,
						name => $snap_name,
						date_min => $snap_date_min,
						date_max => $snap_date_max
					},
					$name);

				if ($match) {
					$thins->{$name} = $thin;
				}
			}
		}
		else {
			$thins->{$name} = $thin;
		}
	}

	foreach my $key (keys(%$thins)) {
		$thins->{$key}->{active} = (-b "/dev/zvm/" . $thins->{$key}->{name}) ? 1 : 0;
		$thins->{$key}->{pool} = $thins->{$key}->{segments}->[0]->{args}->[0];
		$thins->{$key}->{pool} =~ s!^/.*/!!g;
	}

	my $h;
	foreach my $filter (keys(%filters)) {
		$h->{$filter} = {
			input => [ keys(%{ { map { $thins->{$_}->{$filter} => 1 } keys(%$thins) } }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'ZVM Thin',
			%$opts
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$thins)))) {
		my $thin = ZHive::Device::Disk::ZVM::Thin->new(name => $hash->{name});
		$thin->status();
		push(@ret, $thin);
	}

	if ($get_orphans) {
		my @vm_snapshots = ZHive::VM::Snapshot->list(name => ['@all']);
		@ret = ZHive::get_orphans({ lv_snapshot_orphans => 1 }, \@ret, \@vm_snapshots);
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

sub activate
{
	my ($self, %opts) = @_;

	return 1 if $self->is_active();

	$self->SUPER::activate();

	# Udev handles symlinking to /dev/zvm, so call udevadm settle to
	# be sure it's available.
	system('udevadm', 'settle', '--timeout=10', '--exit-if-exists=' . $self->get_path());

	if (! $opts{skip_update}) {
		my $zvm = ZHive::Device::Disk::ZVM->new();
		my $device = $zvm->get_device($self->get_name());

		if ($device->{activate} == 0) {
			$device->{activate} = 1;
			$zvm->update_device($device);
		}
	}

	return 1;
}

sub deactivate
{
	my ($self, %opts) = @_;

	$self->SUPER::deactivate() if $self->is_active();

	if (! $opts{skip_update}) {
		my $zvm = ZHive::Device::Disk::ZVM->new();
		my $device = $zvm->get_device($self->get_name());

		if ($device->{activate} == 1) {
			$device->{activate} = 0;
			$zvm->update_device($device);
		}
	}

	return 1;
}

sub resize
{
	my ($self, $raw_size) = @_;

	if (! defined($raw_size)) {
		$self->throw("Missing required argument 'size'.");
	}

	my ($modifier, $size, $unit);
	if ($raw_size =~ m!^([\+-])?(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$modifier = $1;
		$size = $2;
		$unit = $3;
	}
	$unit //= 'b';

	$size = convert_to_bytes($size, $unit);

	if ($size % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	my $current_size = $self->get_size();

	if (defined($modifier)) {
		if ($modifier eq '+') {
			$size += $current_size;
		}
		elsif ($modifier eq '-') {
			$size = $current_size - $size;
		}
		else {
			$self->throw("Unknown size modified '$modifier'.");
		}
	}

	if ($size == $current_size) {
		return 1;
	}

	my $is_active = $self->is_active();
	my $shrink = 0;

	if ($size < $current_size) {
		$shrink = 1;
	}

	if (! $is_active && $shrink) {
		$self->throw("$self->{name} must be active in order to shrink it.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my $device = $zvm->get_device($self->get_name());
	$device->{size} = $size;
	$device->{segments}[0]->{sector_end} = $size >> 9;

	# Only commit if the volume is successfully resized
	$zvm->begin();

	$zvm->update_device($device);
	
	if ($is_active) {
		if ($shrink) {
			$self->discard($size);
		}

		$self->SUPER::resize($size);
	}

	$zvm->commit();

	$self->{size} = $size;

	return 1;
}

sub rename
{
	my ($self, %args) = @_;

	my $orig_name = $self->get_name();
	my $new_name = $args{name};
	if (! defined($new_name)) {
		$new_name = ZHive::Device::Disk::_snapshot_name(name => $orig_name, %args);
	}
	elsif (defined($args{tag}) || defined($args{date})) {
		$self->throw("You cannot pass a name with a date and tag since name overrides the name.");
	}

	if ($self->is_active()) {
		ZHive::Device::Disk::DM::_dmsetup('rename', "zvm-$orig_name", "zvm-$new_name");
	}

	$self->{name} = $new_name;
	$self->{path} = "/dev/zvm/$new_name";

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($orig_name);
	$device->{name} = $new_name;

	return $zvm->update_device($device);
}

sub supports_snapshot
{
	return 1;
}

sub snapshot
{
	my ($self, %args) = @_;

	my $pool = $self->get_pool();
	return $pool->lvsnapshot(%args, origin => $self);
}

sub revert
{
	my ($self, %opts) = @_;

	my $backup_date = delete($opts{backup_date}) // ZHive::Date->new();
	my $backup_tag = delete($opts{backup_tag}) // 'reverted';

	if ($opts{snap_date} && ! ref($opts{snap_date})) {
		$opts{snap_date} = ZHive::Date->new(date => $opts{snap_date});
	}

	my $snapshot = $self->get_snapshots(%opts);
	if (! $snapshot) {
		$self->throw("Could not find a snapshot from the provided options.", data => \%opts);
	}

	my $name = $self->get_name();

	$self->deactivate();

	system(qw/udevadm settle --timeout=10/);

	$self->rename(date => $backup_date, tag => $backup_tag);

	return $snapshot->snapshot(name => $name);
}

sub delete
{
	my $self = shift;

	my $pool = $self->get_pool();
	if (! $pool->is_active()) {
		$self->throw("Cannot delete $self->{name} when the pool is inactive!");
	}

	$self->deactivate();

	$pool->delete_thin($self->get_dev_id());

	my $zvm = ZHive::Device::Disk::ZVM->new();
	$zvm->delete_device($self->get_name);

	return 1;
}

sub status
{
	my ($self, %opts) = @_;

	$opts{cache} //= 1;
	if ($opts{cache} && $self->{_status}) {
		return $self->{_status};
	}

	my %status;

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my $hash = $zvm->get_device($self->get_name());

	my $origin = $self->get_origin();

	$status{origin} = $origin ? $origin->get_name() : '';
	$status{activate} = $hash->{activate} ? 'true' : 'false';

	try {
		my $status = $self->dm_status();
		my @status = split(' ', $status);

		if ($status[4] eq '-') {
			$status{data_percent} = sprintf('%.2f', 0);
		}
		else {
			$status{data_percent} = sprintf('%.2f', ($status[3] / $status[4]) * 100);
		}

		$status{active} = 1;
	};
	catch {
		undef($@);
		$status{active} = 0;
	};

	$status{lv_size} = eval { convert_from_bytes($self->getsize64()) };
	$status{lv_size} //= eval { convert_from_bytes($self->get_size()) };

	$status{lv_size} //= '';
	$status{data_percent} //= '';

	$self->{_status} = \%status;

	return \%status;
}

sub get_dev_id
{
	my $self = shift;

	try {
		$self->{dev_id} = $self->SUPER::get_dev_id();
	};
	catch {
		my $zvm = ZHive::Device::Disk::ZVM->new();
		my $device = $zvm->get_device($self->get_name());

		$self->{dev_id} = $device->{segments}[0]->{args}[1];
	};

	return $self->{dev_id};
}

sub get_dm_name
{
	my $self = shift;

	return 'zvm-' . $self->get_name();
}

sub get_origin
{
	my $self = shift;

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my $meta = $zvm->get_device_meta($self->get_name());

	if (! $meta->{origin_id}) {
		return undef;
	}

	my $pool = $self->get_pool();

	my $origin = $zvm->get_device_by_segment_args(
		$pool->get_path(),
		$meta->{origin_id});

	return undef unless $origin;
	return ZHive::Device::Disk::ZVM::Thin->new(name => $origin->{name});
}

sub get_pool
{
	my $self = shift;

	return $self->{pool_vol} if $self->{pool_vol};

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($self->get_name());

	return $self->{pool_vol} = ZHive::Device::Disk::VOID->new(path => $device->{segments}[0]->{args}[0]);
}

sub get_path
{
	my $self = shift;

	$self->{path} //= '/dev/zvm/' . $self->get_name();

	return $self->{path};
}

sub get_snapshots
{
	my ($self, %opts) = @_;

	return ZHive::Device::Disk::ZVM::Thin->list(%opts, snap_name => $self->get_name());
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM::Thin - Manage device mapper thin objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::Thin;

    my $thin = ZHive::Device::Disk::ZVM::Thin->(name => [$name]);
    $thin->activate();


=head2 Parent

L<ZHive::Device::Disk::DM::Thin>


=head2 Methods

=over 4

=item my @thins = ZHive::Device::Disk::ZVM::Thin->list(I<%filters>);

Returns a list of L<ZHive::Device::Disk::ZVM::Thin> objects.

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> => [ 'I<name1>'[, 'I<name2>', ...] ]

Filters volumes based on the array of names. Supports groups

=item B<path> => [ 'I</dev/zvm/name1>'[, 'I</dev/zvm/name2>', ...] ]

Filters volumes based on the array of paths.

=item B<pool> [ 'I<pool1>'[, 'I<pool2>', ...] ]

Filters volumes based on the array of pools

=item B<orphans> I<0>|I<1>

Returns snapshots that are not in any VM snapshots. Defaults to I<0>

=item B<snap_date> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_min> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_max> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_tag> I<tag>

Returns only snapshots with the provided tag

=item B<snap_name> I<name>

This is the name of a volume without the date and tag

=back


=item $thin->activate(I<%opts>);

Activate $thin

Options:

=over 4

=item B<skip_update> I<1>|I<0>

Do not update the ZVM database. Defaults to 0.

=back


=item $thin->deactivate(I<%opts>);

Deactivate $thin

Options:

=over 4

=item B<skip_update> I<1>|I<0>

Do not update the ZVM database. Defaults to 0.

=back


=item $thin->resize(I<$size>);

Resize $thin. Format for I<$size> is [+-]I<float>[bBsSkKmMgGtTpPeE]. Unit
defaults to bytes.


=item $thin->rename(I<%args>);

Rename $thin

Arguments:

=over 4

=item B<name> I<name>

New name for $thin. If not specified, a snapshot name will be
provided. Default tag is 'manual'.

=item B<tag> I<tag>

Tag for the snapshot name format

=item B<date> I<date>

Date for the snapshot format. I<date> must be a L<ZHive::Date> object.

=back


=item my $bool = $thin->supports_snapshot();

Returns 1 to indicate that $thin supports snapshotting.


=item my $snapshot = $thin->snapshot(I<%args>);

Creates a snapshot of $thin given I<%args>. See lvsnapshot() in
L<ZHive::Device::Disk::ZVM::ThinPool> for details.


=item my $thin = $thin->revert(I<%opts>);

Revert $thin to a previous snapshot

=over 4

=item B<date> I<date>

The date of the snapshot from which to revert.

=item B<tag> I<tag>

The tag of the snapshot from which to revert.

=item B<backup_date> I<date>

The date of the backup snapshot to create. Default is the current date
and time.

=item B<backup_tag> I<tag>

The tag of the backup snapshot to create. Default is 'reverted'.

=back


=item $thin->delete();

Delete $thin


=item my $status = $thin->status();

Returns a hashref of status information, including disk usage.


=item my $id = $thin->get_dev_id();

Returns the device ID of $thin


=item my $mapper_name = $thin->get_dm_name();

Returns the device mapper name of $thin


=item my $origin = $thin->get_origin();

if $thin is a snapshot and the origin volume exists, returns the origin
volume, otherwise returns undef.


=item my $pool = $thin->get_pool();

Returns the L<ZHive::Device::Disk::ZVM::ThinPool> object of $thin


=item my $path = $thin->get_path();

Returns the path of $thin


=item my @snapshots = $thin->get_snapshots(I<%opts>);

Returns a list of snapshots of $thin. This calls
ZHive::Device::Disk::ZVM::Thin->list(I<%opts>, snap_name =>
$self->get_name());

=back

See L<ZHive::Device::Disk::DM::Thin> for more available methods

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
