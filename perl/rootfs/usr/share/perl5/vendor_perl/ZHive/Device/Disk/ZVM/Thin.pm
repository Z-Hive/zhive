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

package ZHive::Device::Disk::ZVM::Thin;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

use DBI;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw(get_next_tx_id _dbi _get_record _get_record_throw _get_records _remove_record);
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
		name	=> 'name_t',
		size	=> 'int_t',
		pool	=> 'ZHive::Device::Disk::ZVM::ThinPool'
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my ($key, $val);

	if (defined($args{path})) {
		$args{name} = $args{path};
		 $args{name} =~ s!^.+/!!g;
	}

	if (defined($args{name})) {
		$key = 'name';
		$val = $args{name};
	}
	elsif (defined($args{tx_id})) {
		$key = 'tx_id';
		$val = $args{tx_id};
	}
	else {
		throw("You must specify a name or tx_id.");
	}

	my $record = _get_record('volumes', $key, $val);
	if (! $record) {
		throw("Cannot find volume where $key=$val");
	}

	$args{name} //= $record->{name};
	$args{size} = $record->{size};

	my $self = $class->SUPER::new(%args);
	my $pool = ZHive::Device::Disk::ZVM::ThinPool->new(id => $record->{pool_id});

	$self->{pool} = $pool;

	return $self;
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

	my $dbh = _dbi();

	# Only commit if the volume is successfully resized
	$dbh->begin_work();

	$dbh->do("UPDATE volumes SET size = ? WHERE id = ?",
		undef, $size, $self->get_id())
		or $self->throw("Failed to update size for $self->{name}.");
	
	if ($is_active) {
		if ($shrink) {
			$self->discard($size);
		}

		my $pool = $self->get_pool();

		$self->dm_reload(0, $size / 512,
			join(' ', 'thin', $pool->get_path(), $self->get_tx_id()));
	}

	$dbh->commit();

	$self->{size} = $size;

	return 1;
}

sub snapshot
{
	my ($self, %args) = @_;

	$args{name} //= ZHive::Device::Disk::_snapshot_name(%args, name => $self->{name});

	my $pool = $self->get_pool();

	my $dbh = _dbi();

	# Only commit if the volume is successfully snapshot
	$dbh->begin_work();

	my $pool_id = $pool->get_id();
	my $tx_id = get_next_tx_id($pool_id);
	$dbh->do("INSERT INTO volumes (name, tx_id, pool_id, size) VALUES(?, ?, ?, ?)",
		undef, $args{name}, $tx_id, $pool_id, $self->get_size())
		or $self->throw("Could not add volume $args{name} to database: $DBI::errstr");

	my $is_active = $self->is_active();
	if ($is_active) {
		$self->dm_suspend();
	}

	try {
		$pool->dm_message(0,
			join(' ', 'create_snap', $tx_id, $self->get_tx_id()));
	};

	if ($is_active) {
		$self->dm_resume();
	}

	catch {
		$self->throw("Failed to snapshot $self->{name}: " . $@->message());
	};

	$dbh->commit();
	
	my $snap = ZHive::Device::Disk::ZVM::Thin->new(name => $args{name});

	if ($args{activate}) {
		$snap->activate();
	}

	return $snap;
}

sub activate
{
	my $self = shift;

	if ($self->is_active()) {
		return 1;
	}

	my $pool = $self->get_pool();

	return ZHive::Device::Disk::DM::dm_create($self->get_name(),
		0, $self->get_size() / 512, 'thin',
		$pool->get_path(), $self->get_tx_id());
}

sub deactivate
{
	my $self = shift;

	if (! $self->is_active()) {
		return 1;
	}

	return $self->dm_remove();
}

sub delete
{
	my $self = shift;

	$self->deactivate();

	my $pool = $self->get_pool();
	if (! $pool->is_active()) {
		$self->throw("Cannot delete $self->{name} when the pool is inactive!");
	}


	print STDERR "Rename tx_id to dev_id\n";
	$pool->dm_message(0, "delete " . $self->get_tx_id());

	_remove_record('volumes', 'name', $self->get_name());

	delete($self->{$_}) foreach keys %$self;
	bless($self, 'DM_DELETED_OBJECT');

	return 1;
}

sub discard
{
	my ($self, $offset) = @_;

	my ($out, $err);
	popen3([ qw/blkdiscard --offset/, $offset, $self->get_path() ],
		undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		$self->throw("Failed to discard $self->{name}: $out $err");
	}

	return 1;
}

sub get_size
{
	my $self = shift;

	return $self->{size} if $self->{size};

	my $record = _get_record_throw('volumes', 'name', $self->{name});

	return $self->{size} = $record->{size};
}

sub get_id
{
	my $self = shift;

	return $self->{id} if $self->{id};

	my $record = _get_record_throw('volumes', 'name', $self->{name});

	return $self->{id} = $record->{id};
}

sub get_tx_id
{
	my $self = shift;

	return $self->{tx_id} if $self->{tx_id};

	my $record = _get_record_throw('volumes', 'name', $self->{name});

	return $self->{tx_id} = $record->{tx_id};
}

sub get_next_tx_id
{
	my $pool_id = shift;

	my $dbh = _dbi();

	my $sth = $dbh->prepare("SELECT tx_id from volumes WHERE pool_id = ? ORDER BY tx_id DESC LIMIT 1");
	$sth->execute($pool_id)
		or throw("Failed to get next tx_id");
	
	my $row = $sth->fetchrow_hashref();
	my $last_tx_id = $row->{tx_id};
	$last_tx_id //= 0;

	return $last_tx_id + 1;
}

sub get_pool
{
	my $self = shift;

	return $self->{pool} if $self->{pool};

	my $record = _get_record_throw('volumes', 'name', $self->{name});

	return ZHive::Device::Disk::ZVM::ThinPool->new(id => $record->{pool_id});
}


sub _get_records
{
	my ($table, $key, $val) = @_;

	my $dbh = _dbi();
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

sub _get_record
{
	my ($table, $key, $val) = @_;

	my @results = _get_records($table, $key, $val);

	if (@results > 1) {
		throw("More than one record returned for query 'SELECT * FROM $table WHERE $key = $val'!");
	}

	return $results[0];
}

sub _get_record_throw
{
	my ($table, $key, $val) = @_;

	my $record = _get_record($table, $key, $val);
	if (! $record) {
		throw("Could not find record for $table where $key=$val! This should never happen.");
	}

	return $record;
}

sub _remove_record
{
	my ($table, $key, $val) = @_;
	my $dbh = _dbi();

	$dbh->do("DELETE FROM $table WHERE $key = ?", undef, $val);
}

sub _dbi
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

ZHive::Device::Disk::ZVM::Thin - Manage device mapper thin objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::Thin;


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=back

See L<ZHive::Device::Disk::DM> for more available methods
