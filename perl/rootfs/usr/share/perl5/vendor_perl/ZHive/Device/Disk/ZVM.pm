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

package ZHive::Device::Disk::ZVM;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

no warnings 'redefine';

use DBI;

use ZHive::Config;
use ZHive::Exception;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw();
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $zvm = $class->SUPER::new(%args);

	$zvm->{_dbh} = dbi();

	return $zvm;
}

sub insert_device
{
	my ($self, $device) = @_;

	my $statement;

	my $dbh = $self->dbi();

	$device->{type_id} = $self->get_device_type_id($device->{type});

	$statement = "INSERT INTO devices (name, size, type_id, activate) VALUES (?, ?, ?, ?)";
	if (! $dbh->do($statement, undef, $device->{name}, $device->{size}, $device->{type_id}, $device->{activate})) {
		# 19 is constraint violation
		if ($DBI::err == 19) {
			$self->throw("ZVM device \"$device->{name}\" already exists.");
		}
		else {
			$self->throw("Failed to create ZVM device \"$device->{name}\": $DBI::errstr");
		}
	}

	my $did = $dbh->last_insert_id(undef, undef, 'devices', 'id');

	if ($device->{meta}) {
		foreach my $key (keys(%{ $device->{meta} })) {
			$statement = "INSERT INTO device_meta (device_id, key, value) VALUES (?, ?, ?)";
			if (! $dbh->do($statement, undef, $did, $key, $device->{meta}->{$key})) {
				$self->throw("Failed to add meta $key => $device->{meta}->{$key} for device $device->{name}");
			}
		}
	}

	foreach my $segment (@{ $device->{segments} }) {
		$statement = "INSERT INTO dm_segments (device_id, sector_start, sector_end, dm_target_id, pending_delete) VALUES (?, ?, ?, ?, ?)";
		if (! $dbh->do($statement, undef, $did, $segment->{sector_start}, $segment->{sector_end}, $self->get_dm_target_id($segment->{dm_target}), 0)) {
			$self->throw("Failed to create ZVM device \"$device->{name}\": $DBI::errstr");
		}

		my $sid = $dbh->last_insert_id(undef, undef, 'dm_segments', 'id');

		my @args = @{ $segment->{args} };
		for my $i (0 .. $#args) {
			my $value = $args[$i];
			my $is_dev = 0;
			if (ref($args[$i]) =~ m!^ZHive::Device::Disk!) {
				$value = $args[$i]->get_path();
				$is_dev = 1;
			}

			$statement = "INSERT INTO dm_segment_args (dm_segment_id, idx, value, is_dev) VALUES (?, ?, ?, ?)";
			if (! $dbh->do($statement, undef, $sid, $i, $value, $is_dev)) {
				$self->throw("Failed to create ZVM device \"$device->{name}\": $DBI::errstr");
			}
		}
	}

	return 1;
}

sub get_device
{
	my ($self, $name) = @_;

	my ($statement, $sth, $sth2);

	my $dbh = $self->dbi();

	$statement = "SELECT * FROM devices WHERE name = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($name);

	my $device = $sth->fetchrow_hashref();
	$sth->finish();

	if (! keys(%$device)) {
		return undef;
	}

	$statement = "SELECT * FROM dm_segments WHERE device_id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($device->{id});

	while (my $segment = $sth->fetchrow_hashref()) {
		$statement = "SELECT value, is_dev FROM dm_segment_args WHERE dm_segment_id = ? ORDER BY idx";
		$sth2 = $dbh->prepare($statement);
		$sth2->execute($segment->{id});

		while (my $arg = $sth2->fetchrow_hashref()) {
			push(@{ $segment->{args} }, $arg->{value});
		}
		$sth2->finish();

		push(@{ $device->{segments} }, $segment);
	}

	$sth->finish();

	return $device;
}

sub get_device_by_segment_args
{
	my ($self, @args) = @_;

	my ($sth, $statement);

	my $dbh = $self->dbi();

	$statement = "SELECT * from dm_segment_args";
	$sth = $dbh->prepare($statement);
	$sth->execute();

	my %segment_args;

	while (my $hash = $sth->fetchrow_hashref()) {
		# idx is always an integer, as it defines the index of the argument
		$segment_args{$hash->{dm_segment_id}}->{$hash->{idx}} = $hash->{value};
	}

	$sth->finish();

	my $segment_args_id;
	foreach my $id (keys(%segment_args)) {
		my $matches = 0;
		my $segment_args_count = scalar(keys(%{ $segment_args{$id} }));
		foreach my $idx (keys(%{ $segment_args{$id} })) {
			if ($args[$idx] && $segment_args{$id}->{$idx} eq $args[$idx]) {
				$matches++;
			}
		}

		if ($matches == scalar(@args) && $matches == $segment_args_count) {
			$segment_args_id = $id;
			last;
		}
	}

	if (! $segment_args_id) {
		return undef;
	}

	$statement = "SELECT name FROM devices JOIN dm_segments"
		. " WHERE devices.id = dm_segments.device_id"
		. " AND dm_segments.id = ?";
	
	$sth = $dbh->prepare($statement);
	$sth->execute($segment_args_id);

	my @results;
	foreach my $hash ($sth->fetchrow_hashref()) {
		push(@results, $hash);
	}

	$sth->finish();

	if (@results > 1) {
		if (! wantarray) {
			$self->throw("More than one result was found, but only one was expected.");
		}

		return map { $self->get_device($_->{name}) } @results;
	}
	else {
		return $self->get_device($results[0]->{name});
	}
}

sub update_device
{
	my ($self, $device) = @_;

	my ($statement, $sth);

	my $dbh = $self->dbi();

	$statement = "UPDATE devices SET name = ?, size = ?, activate = ? WHERE id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($device->{name}, $device->{size}, $device->{activate}, $device->{id});
	$sth->finish();

	foreach my $segment (@{ $device->{segments} }) {
		$statement = "UPDATE dm_segments SET sector_start = ?, sector_end = ? WHERE id = ?";
		$sth = $dbh->prepare($statement);
		$sth->execute($segment->{sector_start}, $segment->{sector_end}, $segment->{id});
		$sth->finish();

		my $idx = 0;
		foreach my $arg (@{ $segment->{args} }) {
			my $value = $arg;
			my $is_dev = 0;
			if (ref($arg) =~ m!^ZHive::Device::Disk!) {
				$value = $arg->get_path();
				$is_dev = 1;
			}
			elsif ($arg =~ m!^/dev/!) {
				$is_dev = 1;
			}

			$statement = "UPDATE dm_segment_args SET value = ?, is_dev = ? WHERE dm_segment_id = ? AND idx = ?";
			$sth = $dbh->prepare($statement);
			$sth->execute($value, $is_dev, $segment->{id}, $idx);
			$sth->finish();

			$idx++;
		}
	}

	return 1;
}

sub delete_device
{
	my ($self, $name) = @_;

	my $dev_id = $self->get_device_id($name);

	if (! $dev_id) {
		$self->throw("Could not get device_id for $name");
	}

	my ($statement, $sth, $sth2);
	my $dbh = $self->dbi();

	$statement = "SELECT id FROM dm_segments WHERE device_id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($dev_id);

	foreach my $segment ($sth->fetchrow_hashref()) {
		$statement = "DELETE FROM dm_segment_args WHERE dm_segment_id = ?";
		$sth2 = $dbh->prepare($statement);
		$sth2->execute($segment->{id});
		$sth2->finish();
	}
	$sth->finish();

	$statement = "DELETE FROM dm_segments WHERE device_id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($dev_id);
	$sth->finish();

	$statement = "DELETE FROM devices WHERE id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($dev_id);
	$sth->finish();

	$statement = "DELETE FROM device_meta WHERE device_id = ?";
	$sth = $dbh->prepare($statement);
	$sth->execute($dev_id);
	$sth->finish();

	return 1;
}

sub get_device_meta
{
	my ($self, $name) = @_;

	my $dbh = $self->dbi();
	my $statement = "SELECT key, value FROM device_meta WHERE device_id = ?";
	my $sth = $dbh->prepare($statement);
	$sth->execute($self->get_device_id($name));

	my $meta;
	foreach my $row ($sth->fetchrow_hashref()) {
		next unless $row;
		$meta->{$row->{key}} = $row->{value};
	}

	$sth->finish();

	return $meta;
}

sub update_device_meta_value
{
	my ($self, $name, $key, $value) = @_;

	my $dbh = $self->dbi();
	my $statement = "UPDATE device_meta SET value = ? WHERE device_id = ? AND key = ?";
	my $sth = $dbh->prepare($statement);
	$sth->execute($value, $self->get_device_id($name), $key);
	$sth->finish();

	return 1;
}

sub increment_device_meta_value
{
	my ($self, $name, $key) = @_;

	my $dbh = $self->dbi();
	my $statement = "UPDATE device_meta SET value = value + 1 WHERE device_id = ? AND key = ?";
	my $sth = $dbh->prepare($statement);
	$sth->execute($self->get_device_id($name), $key);
	$sth->finish();

	return 1;
}

sub get_devices_by_segment_type
{
	my ($self, $type) = @_;
	my ($statement, $sth, @devices);

	my $dbh = $self->dbi();

	$statement = "SELECT d.name FROM devices d, dm_segments s, dm_targets t";
	$statement .= " WHERE s.device_id = d.id AND s.dm_target_id = t.id";
	$statement .= " AND t.name = ?";

	$sth = $dbh->prepare($statement);
	$sth->execute($type);

	while (my $row = $sth->fetchrow_hashref()) {
		push(@devices, $self->get_device($row->{name}));
	}

	return @devices;
}

sub get_dependant_devices
{
	my ($self, $path) = @_;
	my ($statement, $sth, @devices);

	my $dbh = $self->dbi();

	$statement = "SELECT d.name FROM devices d, dm_segments s, dm_segment_args a";
	$statement .= " WHERE s.device_id = d.id AND s.id = a.dm_segment_id";
	$statement .= " AND a.is_dev = 1 AND a.value = ?";

	$sth = $dbh->prepare($statement);
	$sth->execute($path);

	while (my $row = $sth->fetchrow_hashref()) {
		push(@devices, $self->get_device($row->{name}));
	}

	return @devices;
}

sub get_device_args
{
	my ($self, $name) = @_;
	my ($statement, $sth, @args);

	my $dbh = $self->dbi();

	$statement = "SELECT a.value FROM devices d, dm_segments s, dm_segment_args a";
	$statement .= " WHERE s.device_id = d.id AND s.id = a.dm_segment_id";
	$statement .= " AND a.is_dev = 1 AND d.name = ?";

	$sth = $dbh->prepare($statement);
	$sth->execute($name);

	while (my $row = $sth->fetchrow_hashref()) {
		push(@args, $row->{value});
	}

	return @args;
}

sub detect_class
{
	my ($class, %args) = @_;

	if (! $args{name}) {
		if (! $args{path}) {
			throw("Missing name and path");
		}

		if ($args{path} !~ m!^/dev/zvm/!) {
			return undef;
		}

		$args{name} //= $args{path};
		$args{name} =~ s!.*/!!g;
	}

	my $query;
	$query = "SELECT t.name FROM devices d, dm_targets t, dm_segments s";
	$query .= " WHERE d.id = s.device_id AND t.id = s.dm_target_id";
	$query .= " AND d.name = ?";

	my $dbh = dbi();
	my $sth = $dbh->prepare($query);
	$sth->execute($args{name});

	my $subclass;
	my $row = $sth->fetchrow_hashref();
	$subclass = $row->{name};
	$sth->finish();

	if (defined($subclass)) {
		if ($subclass eq 'thin') {
			$args{path} = "/dev/zvm/$args{name}";
			return "${class}::Thin";
		}
		elsif ($subclass eq 'thin-pool') {
			return "${class}::ThinPool";
		}
		else {
			throw("Unsupported subclass $subclass");
		}
	}

	return undef;
}

sub generate_dm_table
{
	my ($self, $device) = @_;

	my @table;
	foreach my $segment (@{ $device->{segments} }) {
		push(@table, [
			$segment->{sector_start},
			$segment->{sector_end},
			$self->get_dm_target($segment->{dm_target_id}),
			@{ $segment->{args} }
		]);
	}

	return @table;
}

sub get_device_id
{
	my ($self, $name) = @_;

	my $dbh = $self->dbi();
	my $statement = "SELECT id FROM devices WHERE name = ?";
	my $sth = $dbh->prepare($statement);
	$sth->execute($name);

	my $row = $sth->fetchrow_hashref();
	$sth->finish();

	return undef unless defined($row);
	return $row->{id};
}

sub get_device_type
{
	my ($self, $name) = @_;

	my $dbh = $self->dbi();

	my $query = "SELECT t.type FROM device_types t, devices d WHERE d.type_id = t.id AND d.name = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($name);
	my $row = $sth->fetchrow_hashref();
	$sth->finish();

	return undef unless defined($row);
	return $row->{type};
}

sub get_device_type_id
{
	my ($self, $type) = @_;

	my $dbh = $self->dbi();

	my $query = "SELECT id FROM device_types WHERE type = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($type);
	my $row = $sth->fetchrow_hashref();
	$sth->finish();

	return undef unless defined($row);
	return $row->{id};
}

sub get_dm_target
{
	my ($self, $target_id) = @_;

	my $dbh = dbi();

	my $query = "SELECT name FROM dm_targets WHERE id = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($target_id);
	my $row = $sth->fetchrow_hashref();
	$sth->finish();

	return undef unless defined($row);
	return $row->{name};
}

sub get_dm_target_id
{
	my ($self, $target) = @_;

	my $dbh = dbi();

	my $query = "SELECT id FROM dm_targets WHERE name = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($target);
	my $row = $sth->fetchrow_hashref();
	$sth->finish();

	return undef unless defined($row);
	return $row->{id};
}

sub udev_get_device
{
	my ($self, $name) = @_;

	my $device = $self->get_device($name);

	if ($device) {
		return $device;
	}

	my $dbh = $self->dbi();

	my $statement = "SELECT * FROM udev_tmp WHERE name = ?";
	my $sth = $dbh->prepare($statement);
	$sth->execute($name);

	$device = $sth->fetchrow_hashref();
	$sth->finish();

	return keys(%$device) ? 1 : 0;
}

our $dbh;
sub dbi
{
	return $dbh if defined $dbh;

	my $dbfile = ZHive::Config->dm->sqlite();
	$dbh = DBI->connect("dbi:SQLite:dbname=$dbfile","","")
		or throw("Failed to open ZVM database: $!");

	if (! -s $dbfile) {
		_init_db($dbh);
	}

	return $dbh;
}

sub begin
{
	my ($self, $name) = @_;

	if ($name) {
		$dbh->do("INSERT INTO udev_tmp (name) VALUES (?)", undef, $name);
	}

	return $self->{_dbh}->begin_work();
}

sub commit
{
	my ($self, $name) = @_;

	my $ret = $self->{_dbh}->commit();

	if ($name) {
		$dbh->do("DELETE FROM udev_tmp WHERE name = ?", undef, $name);
	}

	return $ret;
}

sub rollback
{
	my ($self, $name) = @_;

	my $ret = $self->{_dbh}->rollback();

	if ($name) {
		$dbh->do("DELETE FROM udev_tmp WHERE name = ?", undef, $name);
	}

	return $ret;
}

sub _init_db
{
	my $dbh = shift;

	my $dbfile = ZHive::Config->dm->sqlite();

	$dbh->do(q{CREATE TABLE IF NOT EXISTS device_types (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		type VARCHAR(255) UNIQUE NOT NULL
	)}) or throw("Cannot create table device_types: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS dm_targets (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		name VARCHAR(255) UNIQUE NOT NULL,
		docs VARCHAR(4095) NOT NULL
	)}) or throw("Cannot create table dm_targets: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS devices (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		name VARCHAR(255) UNIQUE NOT NULL,
		type_id INTEGER NOT NULL,
		size INTEGER NOT NULL,
		activate BOOLEAN DEFAULT 1 NOT NULL,
		FOREIGN KEY(type_id) REFERENCES device_types(id)
	)}) or throw("Cannot create table devices: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS device_meta (
		device_id INTEGER NOT NULL,
		key VARCHAR(255) NOT NULL,
		value VARCHAR(255) NOT NULL,
		CONSTRAINT dev_id_key_value_unique UNIQUE (device_id, key, value),
		FOREIGN KEY(device_id) REFERENCES devices(id)
	)}) or throw("Cannot create table device_meta: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS dm_segments (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		device_id INTEGER NOT NULL,
		dm_target_id INTEGER NOT NULL,
		sector_start INTEGER NOT NULL,
		sector_end INTEGER NOT NULL,
		pending_delete BOOLEAN DEFAULT 0 NOT NULL,
		FOREIGN KEY(device_id) REFERENCES devices(id),
		FOREIGN KEY(dm_target_id) REFERENCES dm_targets(id)
	)}) or throw("Cannot create table dm_segments: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS dm_segment_args (
		dm_segment_id INTEGER NOT NULL,
		idx INTEGER NOT NULL,
		value VARCHAR(255) NOT NULL,
		is_dev BOOLEAN DEFAULT 0 NOT NULL,
		CONSTRAINT dm_segment_id_idx_unique UNIQUE (dm_segment_id, idx),
		FOREIGN KEY(dm_segment_id) REFERENCES dm_segments(id)
	)}) or throw("Cannot create table dm_segment_args: $DBI::errstr");

	$dbh->do(q{CREATE INDEX IF NOT EXISTS segment_value_is_dev ON dm_segment_args (value,is_dev)});

	$dbh->do("INSERT OR IGNORE INTO device_types (type)
		VALUES (?), (?)", undef,
		'dm', 'bcache'
	) or throw("Failed to insert into device_types: $DBI::errstr");

	$dbh->do("INSERT OR IGNORE INTO dm_targets (name, docs)
		VALUES (?, ?), (?, ?), (?, ?), (?, ?), (?, ?), (?, ?), (?, ?)", undef,
		'linear', 'https://www.kernel.org/doc/Documentation/device-mapper/linear.txt',
		'snapshot', 'https://www.kernel.org/doc/Documentation/device-mapper/snapshot.txt',
		'thin', 'https://www.kernel.org/doc/Documentation/device-mapper/thin-provisioning.txt',
		'thin-pool', 'https://www.kernel.org/doc/Documentation/device-mapper/thin-provisioning.txt',
		'crypt', 'https://www.kernel.org/doc/Documentation/device-mapper/dm-crypt.txt',
		'cache', 'https://www.kernel.org/doc/Documentation/device-mapper/cache.txt',
		'zero', 'https://www.kernel.org/doc/Documentation/device-mapper/zero.txt'
	) or throw("Failed to insert into dm_targets: $DBI::errstr");

	# This table exists because we need udev to handle symlink
	# creation for devices when they are first made, however, we do
	# not commit changes to the database until we have confirmed that
	# the device mapper was created, so /usr/lib/udev/zvm will not be
	# able to find it in the database, which is how it knows to create
	# the symlink to /dev/zvm/ . As such, temporarily create an entry
	# in this table to be checked by /usr/lib/udev/zvm.
	$dbh->do(q{CREATE TABLE IF NOT EXISTS udev_tmp (
		name VARCHAR(255) UNIQUE NOT NULL
	)}) or throw("Cannot create table dm_segments: $DBI::errstr");
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM - ZHive Volume Manager


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM;

    my $zvm = ZHive::Device::Disk::ZVM->new();
    my @devices = $zvm->get_devices_by_segment_type('thin-pool');


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item $zvm->insert_device(I<$device>);

Insert a new device in the database based on the passed hashref.

Hashref format:

=over 4

=item B<name> I<name>

Device name

=item B<size> I<size>

Device size in bytes

=item B<type> I<dm>|I<bcache>

Device type. Currently supports dm and bcache.

=item B<activate> I<1>|I<0>

Whether or not the device should be activated. Defaults to 1.

=item B<meta> I<hashref>

A hashref of metadata values. For ZVM::Thin objects, this would include
the origin_id, and for ZVM::ThinPool objects, this would include
next_dev_id.

=item B<segments> I<arrayref>

An arrayref of segements for the device.

Segment format:

=over 4

=item B<sector_start> I<int>

Segment sector start

=item B<sector_end> I<int>

Segment sector end

=item B<dm_target> I<thin>|I<thin-pool>

Segment DM target. Currently supports thin-pool and thin.

=item B<args> I<arrayref>

An arrayref of segment arguments. See documentation for the selected
dm_target for details.

=back

=back


=item my $device = $zvm->get_device(I<$name>);

Returns the device of the given name if it exists, otherwise returns
undef.


=item my $device = $zvm->get_device_by_segment_args(I<@args>);

Returns the device that has the specified segment args. Note that the
order and number of arguments must match as well. Returns undef if
no device is found.


=item $zvm->update_device(I<$device>);

Update device given the provided hashref. Format of I<$device> is the
same as insert_device();


=item $zvm->delete_device(I<$name>);

Delete the device of the given name. Throws if I<$name> does not exist.


=item my $meta = $zvm->get_device_meta(I<$name>);

Returns the device meta of the device with the given name. Returns undef
if I<$name> does not exist.


=item $zvm->update_device_meta_value(I<$name>, I<$key>, I<$value>);

Updates the meta key I<$key> to I<$value> of the device I<$name>. Has
no effect if I<$name> does not exist.


=item $zvm->increment_device_meta_value(I<$name>, I<$key>);

Increments the meta value of I<$key> by 1 for the device I<$name>. Has
no effect if I<$name> does not exist.


=item my @devices = $zvm->get_devices_by_segment_type(I<$type>);

Returns an array of devices of the given segment type.


=item my @devices = $zvm->get_dependant_devices(I<$path>);

Returns an array of devices that depend on the device I<$path>. For
example, if I<$path> is a thin-pool, it will return all thin devices
that belong to that thin-pool.


=item my @args = $zvm->get_device_args(I<$name>);

Returns an array of arguments for the device I<$name>. Returns an empty
array if I<$name> does not exist.


=item my $class = $zvm->detect_class(I<%args>);

Detect class of the device defined by the provided argument(s).

Arguments:

=over 4

=item B<name> I<name>

Name of the device

=item B<path> I<path>

Path of the device

=back


=item my @table = $zvm->generate_dm_table(I<$device>);

Create a device mapper table of the provided device hashref and returns
it as an array.


=item my $id = $zvm->get_device_id(I<$name>);

Returns the device ID of the device I<$name>. Returns undef if I<$name>
does not exist.


=item my $type = $zvm->get_device_type(I<$name>);

Returns the device type of the device I<$name>. Returns undef if I<$name>
does not exist.


=item my $id = $zvm->get_device_type_id(I<$type>);

Returns the ID of I<$type>. Returns undef if I<$type> does not exist.


=item my $target = $zvm->get_dm_target(I<$target_id>);

Returns the target name of the target with ID I<$target_id>. Returns
undef if I<$target_id> does not exist.


=item my $id = $zvm->get_dm_target_id(I<$target>);

Returns the target ID of the target with name I<$target>. Returns undef
if I<$target> does not exist.


=item my $bool = $zvm->udev_get_device(I<$name>);

Returns 1 if I<$name> exists in the ZVM database, otherwise returns
0. This also returns 1 if the device is in the udev_tmp table.


=item $zvm->begin();

Begin and SQL transaction


=item $zvm->commit();

Commit an SQL transaction


=item $zvm->rollback();

Rollback an SQL transaction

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
