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

package ZHive::Device::Disk::ZVM::ThinPool;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

use DBI;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;

use ZHive::Device::Disk::ZVM::Thin qw(get_next_tx_id _dbi _get_record _get_record_throw _get_records _remove_record);

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT_OK = qw(get_chunk_size get_tmeta get_tdata);
}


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
		tdata_path	=> 'path_t',
		tmeta_path	=> 'path_t',
		chunk_size	=> 'int_t'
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
	elsif (defined($args{id})) {
		$key = 'id';
		$val = $args{id};
	}
	else {
		throw("You must specify a name or id.");
	}

	my $record = _get_record('pools', $key, $val);
	if (! $record) {
		throw("Cannot find pool where $key=$val");
	}

	$args{name} //= $record->{name};
	$args{tdata_path} = $record->{tdata_path};
	$args{tmeta_path} = $record->{tmeta_path};
	$args{chunk_size} = $record->{chunk_size};

	delete($args{id});

	return $class->SUPER::new(%args);
}

sub create
{
	my ($class, %args) = @_;

	# Validate that tdata and tmeta are block devices.
	(-b $args{tdata_path}) or throw("$args{tdata_path} is not a block device.");
	(-b $args{tmeta_path}) or throw("$args{tmeta_path} is not a block device.");

	# Set default chunk size, validate the range, and validate that
	# it is a multiple of 128.
	$args{chunk_size} //= 128;

	if ($args{chunk_size} < 128 || $args{chunk_size} > 2097152) {
		throw("Chunk size must be between 128 (64KB) and 2097152 (1GB).");
	}

	if ($args{chunk_size} % 128 != 0) {
		throw("Chunk size must be a multiple of 128.");
	}

	my $dbh = _dbi();
	$dbh->do("INSERT INTO pools (name, tdata_path, tmeta_path, chunk_size) VALUES(?, ?, ?, ?)",
		undef, $args{name}, $args{tdata_path}, $args{tmeta_path}, $args{chunk_size})
		or throw("Could not add pool $args{name}: $DBI::errstr");

	my $self = $class->new(name => $args{name});

	if ($args{activate}) {
		$self->activate();
	}

	return $self;
}

sub lvcreate
{
	my ($self, %args) = @_;

	if (_get_record('volumes', 'name', $args{name})) {
		$self->throw("A volume with the name '$args{name}' already exists.");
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

	my $tx_id = get_next_tx_id($self->get_id());

	my $dbh = _dbi();

	# Only commit if the volume is successfully created
	$dbh->begin_work();

	$dbh->do("INSERT INTO volumes (name, tx_id, pool_id, size) VALUES(?, ?, ?, ?)",
		undef, $args{name}, $tx_id, $self->get_id(), $size)
		or $self->throw("Failed to create volume $args{name}: $DBI::errstr");

	$self->dm_message(0, "create_thin $tx_id");

	$dbh->commit();
	
	my $lv = ZHive::Device::Disk::ZVM::Thin->new(name => $args{name});
	$lv->activate();

	return $lv;
}

sub resize
{
	my ($self, $size) = @_;

	my $tdata = $self->get_tdata();

	$tdata->resize($size);

	if ($self->is_active()) {
		$self->dm_reload(0, $tdata->getsz(),
			"thin-pool $self->{tmeta_path} $self->{tdata_path} $self->{chunk_size} 0");
	}

	return 1;
}

sub resize_meta
{
	my ($self, $size) = @_;

	my $tmeta = $self->get_tmeta();

	$tmeta->resize($size);

	if ($self->is_active()) {
		my $tdata = $self->get_tdata();
		$self->dm_reload(0, $tdata->getsz(),
			"thin-pool $self->{tmeta_path} $self->{tdata_path} $self->{chunk_size} 0");
	}

	return 1;
}

sub get_pools
{
	my ($class, $name) = @_;

	my @results;
	if (defined($name)) {
		@results = _get_records('pools', 'name', $name);
	}
	else {
		@results = _get_records('pools');
	}

	my @pools;
	foreach my $p (@results) {
		push(@pools, $class->new(name => $p->{name}));
	}

	return @pools;
}

sub get_chunk_size
{
	my $self = shift;

	my @table = $self->dm_table();

	return $table[0]->[5] * 512;
}

sub get_tdata
{
	my $self = shift;

	my $tdata_path = $self->{tdata_path};

	my %args;

	if (defined($tdata_path)) {
		$args{path} = $tdata_path;
	}
	else {
		my @table = $self->dm_table();
		($args{major}, $args{minor}) = split(':', $table[0]->[5]);
	}

	return ZHive::Device::Disk->detect(%args);
}

sub get_tmeta
{
	my $self = shift;

	my $tmeta_path = $self->{tmeta_path};

	my %args;

	if (defined($tmeta_path)) {
		$args{path} = $tmeta_path;
	}
	else {
		my @table = $self->dm_table();
		($args{major}, $args{minor}) = split(':', $table[0]->[4]);
	}

	return ZHive::Device::Disk->detect(%args);
}

sub delete
{
	my $self = shift;

	return _remove_record('pools', 'name', $self->get_name());
}


# The methods below are effectively (or entirely) duplicated from ZVM::Thin.

sub activate
{
	my $self = shift;

	if ($self->is_active()) {
		return 1;
	}

	my $tdata = $self->get_tdata();

	return ZHive::Device::Disk::DM::dm_create($self->get_name(),
		0, $tdata->getsz(),"thin-pool",
		$self->{tmeta_path}, $self->{tdata_path}, $self->{chunk_size}, 0);
}

sub deactivate
{
	my $self = shift;

	if (! $self->is_active()) {
		return 1;
	}

	return $self->dm_remove();
}

sub get_id
{
	my $self = shift;

	return $self->{id} if $self->{id};

	my $dbh = _dbi();
	my $record = _get_record_throw('pools', 'name', $self->get_name());

	return $self->{id} = $record->{id};
}


1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM::ThinPool - Manage device mapper thinpool objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::ThinPool;


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=back

See L<ZHive::Device::Disk::DM> for more available methods
