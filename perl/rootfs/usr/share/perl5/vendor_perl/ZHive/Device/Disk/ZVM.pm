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

sub activate
{
	my $self = shift;

	if ($self->is_active()) {
		return 1;
	}

	return $self->create();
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

sub dbi
{
	my $dbfile = ZHive::Config->dm->sqlite();
	my $dbh = DBI->connect("dbi:SQLite:dbname=$dbfile","","");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS pools (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		name VARCHAR(255) UNIQUE NOT NULL,
		tdata_path VARCHAR(4096) UNIQUE NOT NULL,
		tmeta_path VARCHAR(4096) UNIQUE NOT NULL,
		chunk_size INTEGER NOT NULL
		)}) or throw("Cannot create table pools: $DBI::errstr");

	$dbh->do(q{CREATE TABLE IF NOT EXISTS volumes (
		id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
		name VARCHAR(255) UNIQUE NOT NULL,
		tx_id INTEGER NOT NULL,
		pool_id INTEGER NOT NULL,
		size BIGINT NOT NULL,
		FOREIGN KEY(pool_id) REFERENCES pools(id),
		CONSTRAINT id_tx_id_unique UNIQUE (id, tx_id)
		)}) or throw("Cannot create table volumes: $DBI::errstr");
	
	$dbh->do(q{CREATE INDEX IF NOT EXISTS tx_id_index ON volumes (tx_id)});

	return $dbh;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM - ZHive Volume Manager


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM;


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=back
