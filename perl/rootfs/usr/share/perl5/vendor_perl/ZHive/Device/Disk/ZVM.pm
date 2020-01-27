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

package ZHive::Device::Disk::ZVM;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

use DBI;

use ZHive::Config;
use ZHive::Exception;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw(dbi get_record get_record_throw get_records remove_record);
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $zvm = $class->SUPER::new(%args);

	$zvm->{_dbh} = dbi();
	$zvm->init_db();

	return $zvm;
}

sub detect_class
{
	my ($class, %args) = @_;

	if (! $args{name}) {
		if (! $args{path}) {
			throw("Missing name and path");
		}

		$args{name} //= $args{path};
		$args{name} =~ s!.*/!!g;
	}

	my $query;
	$query = "SELECT t.name FROM devices d, dm_targets t, dm_segments s";
	$query .= " WHERE d.id = s.device_id AND s.dm_target_id = t.id";
	$query .= " AND d.name = ?";

	my $dbh = dbi();
	my $sth = $dbh->prepare($query);
	$sth->execute($args{name});

	my $subclass;
	while (my $row = $sth->fetchrow_hashref()) {
		$subclass = $row->{name};
	}

	if (defined($subclass)) {
		if ($subclass eq 'thin') {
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

sub activate
{
	my $self = shift;

	if ($self->is_active()) {
		return 1;
	}

	return $self->create();
}

sub get_device_type
{
	my $name = shift;

	my $dbh = dbi();

	my $query = "SELECT t.type_id FROM device_types t, devices d WHERE d.type_id = t.id AND d.name = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($name);
	my $row = $sth->fetchrow_hashref();

	return undef unless defined($row);
	return $row->{type};
}

sub get_device_type_id
{
	my $type = shift;

	my $dbh = dbi();

	my $query = "SELECT id FROM device_types WHERE type = ?";
	my $sth = $dbh->prepare($query);

	$sth->execute($type);
	my $row = $sth->fetchrow_hashref();

	return undef unless defined($row);
	return $row->{id};
}

sub db_create
{
	my %args = @_;

	my $type_id = get_device_type_id($args{type});
	if (! defined($type_id)) {
		throw("Unsupported device type '$args{type}'");
	}

	$args{activate} //= 1;

	my $dbh = dbi();
	$dbh->begin_work();

	$dbh->do("INSERT INTO devices (name, size, type_id, activate) VALUES (?, ?, ?, ?)", undef
		$args{name}, $args{size}, $type_id, $args{activate});

	foreach my $segment (@{ $args{segments} }) {
		my @args = @{ $segment->{args} };
		for my $i (0 .. $#args) {

		}
	}
}

sub get_records
{
	my ($table, $key, $val) = @_;

	my $dbh = dbi();
	my $sth;

	my $query;
	if (defined($key)) {
		if (! defined($val)) {
			throw("Key ($key) provided but no value was specified.");
		}
		$query = "SELECT * FROM $table WHERE $key = ?";
		$sth = $dbh->prepare($query);
		$sth->execute($val);
	}
	else {
		$query = "SELECT * FROM $table";
		$sth = $dbh->prepare($query);
		$sth->execute();
	}

	my @results;
	while (my $row = $sth->fetchrow_hashref()) {
		push(@results, $row);
	}

	$sth->finish();

	if (defined($DBI::errstr)) {
		throw("Could not retrieve record for query \"$query\": $DBI::errstr");
	}

	return @results;
}

sub get_record
{
	my ($table, $key, $val) = @_;

	my @results = get_records($table, $key, $val);

	if (@results > 1) {
		throw("More than one record returned for query 'SELECT * FROM $table WHERE $key = $val'!");
	}

	return $results[0];
}

sub get_record_throw
{
	my ($table, $key, $val) = @_;

	my $record = get_record($table, $key, $val);
	if (! $record) {
		throw("Could not find record for $table where $key=$val! This should never happen.");
	}

	return $record;
}

sub remove_record
{
	my ($table, $key, $val) = @_;
	my $dbh = dbi();

	$dbh->do("DELETE FROM $table WHERE $key = ?", undef, $val);
}

our $dbh;
sub dbi
{
	my $dbfile = ZHive::Config->dm->sqlite();
	$dbh //= DBI->connect("dbi:SQLite:dbname=$dbfile","","");

	return $dbh;
}

sub begin
{
	my $self = shift;
	return $self->{_dbh}->begin_work();
}

sub commit
{
	my $self = shift;
	return $self->{_dbh}->commit();
}

sub rollback
{
	my $self = shift;
	return $self->{_dbh}->rollback();
}

sub init_db
{
	my $self = shift;

	my $dbfile = ZHive::Config->dm->sqlite();

	my $dbh = $self->{_dbh};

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
		value VARCHAR(255) UNIQUE NOT NULL,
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
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM - ZHive Volume Manager


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM;


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=back
