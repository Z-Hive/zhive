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

package ZHive::Device::Disk::DM::Thinpool;
use parent 'ZHive::Device::Disk::DM';

use ZHive::Common;
use ZHive::Exception;

use strict;
use warnings;

no warnings 'redefine';

our $_pid //= $$;

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name			=> 'name_t',
		meta_vol		=> 'zhive_disk_t',
		data_vol		=> 'zhive_disk_t',
		blocksize		=> 'int_t',
		low_water_mark	=> 'int_t',
		features		=> 'ARRAY'
	};
}

sub _class_vars_required
{
	return [ qw/name meta_vol data_vol blocksize/ ];
}

# thin-pool <metadata dev> <data dev> <data block size (sectors)> \
#           <low water mark (blocks)> [<number of feature args> [<arg>]*]
sub new
{
	my $class = shift;
	my %args = @_;

	$args{features} //= [];

	if ($args{path}) {
		$args{name} //= $args{path};
		$args{name} =~ s!.*/!!g;
	}

	my @table;
	if (defined($args{name}) && ! defined($args{meta_vol})) {
		@table = ZHive::Device::Disk::DM::dm_table($args{name});
		if ($table[0]->[2] ne 'thin-pool') {
			throw("$args{name} is not a thin-pool object (" . $table[0]->[2] . ")");
		}

		my ($major, $minor, $mapper_name);
		($major, $minor) = split(':', $table[0]->[3]);
		$mapper_name = ZHive::Device::Disk::DM::get_mapper_name($major, $minor);
		$args{meta_vol} = ZHive::Device::Disk::DM->new(path => "/dev/mapper/$mapper_name");

		($major, $minor) = split(':', $table[0]->[4]);
		$mapper_name = ZHive::Device::Disk::DM::get_mapper_name($major, $minor);
		$args{data_vol} = ZHive::Device::Disk::DM->new(path => "/dev/mapper/$mapper_name");

		$args{blocksize} = $table[0]->[5];
		$args{low_water_mark} = $table[0]->[6];
		if ($table[0]->[7] > 0) {
			for (my $i = 8; $i < 8 + $table[0]->[7]; $i++) {
				push(@{ $args{features} }, $table[0]->[$i]);
			}
		}
	}
	else {
		$args{low_water_mark} //= 0;
	}

	my $o = $class->SUPER::new(%args);
	$o->get_meta_vol();
	$o->get_data_vol();

	return $o;
}

sub activate
{
	my $self = shift;

	return 1 if $self->is_active();

	my $meta_vol = $self->get_meta_vol();
	my $data_vol = $self->get_data_vol();
	my @features = $self->get_features();
	my $num_features = @features;

	return ZHive::Device::Disk::DM::dm_create($self->get_dm_name(),
		[ 0, $data_vol->getsz(),"thin-pool",
		$meta_vol->get_path(), $data_vol->get_path(),
		$self->get_blocksize(), $self->get_low_water_mark(),
		$num_features, @features ]);
}

sub create
{
	my $self = shift;

	return $self->activate();
}

sub deactivate
{
	my $self = shift;

	return 1 if ! $self->is_active();

	return $self->dm_remove();
}

sub resize
{
	my ($self, $size) = @_;

	my $data_vol = $self->get_data_vol();
	$data_vol->resize($size);

	if ($self->is_active()) {
		$self->dm_reload();
	}
}

sub resize_meta
{
	my ($self, $size) = @_;

	my $meta_vol = $self->get_meta_vol();
	$meta_vol->resize($size);

	if ($self->is_active()) {
		$self->dm_reload();
	}
}

sub dm_reload
{
	my $self = shift;

	my $meta_vol = $self->get_meta_vol();
	my $data_vol = $self->get_data_vol();
	my @features = $self->get_features();
	my $num_features = @features;

	my @table;

	push(@table, $meta_vol->get_path(), $data_vol->get_path(),
		$self->get_blocksize(), $self->get_low_water_mark(),
		$num_features, @features);

	$self->SUPER::dm_reload(0, $data_vol->getsz(),
		"thin-pool " . join(' ', @table));
}

sub create_thin
{
	my ($self, $dev_id) = @_;

	return $self->dm_message(0, "create_thin $dev_id");
}

sub create_snap
{
	my ($self, $dev_id, $orig_id) = @_;

	my $origin = ZHive::Device::Disk::DM::thin->new(dev_id => $orig_id);

	my $active = $origin->is_active();
	if ($active) {
		$origin->dm_suspend();
	}

	my ($ret, $throw);
	try {
		$ret = $self->dm_message(0, "create_snap $dev_id $orig_id");
	};
	catch {
		$throw = $@;
		undef($@);
	};

	if ($active) {
		$origin->dm_resume()
	}

	$self->throw($throw) if $throw;

	return $ret;
}

sub delete_thin
{
	my ($self, $dev_id) = @_;

	return $self->dm_message(0, "delete $dev_id");
}

sub set_transaction_id
{
	my ($self, $curr_id, $new_id) = @_;

	return $self->dm_message(0, "set_transaction_id $curr_id $new_id");
}

sub reserve_metadata_snap
{
	my $self = shift;

	$self->{_reserved_metadata} = 1;

	return $self->dm_message(0, 'reserve_metadata_snap');
}

sub release_metadata_snap
{
	my $self = shift;

	delete($self->{_reserved_metadata});

	return $self->dm_message(0, 'release_metadata_snap');
}

sub held_metadata
{
	my $self = shift;

	my $status = $self->dm_status();
	my @status = split(' ', $status);

	return $status[6] eq '-' ? 0 : 1;
}

sub thindump
{
	my ($self, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %args = @args;

	my $thinmeta_dir = delete($args{thinmeta_dir});

	if (! $thinmeta_dir) {
		$thinmeta_dir = ZHive::Config->paths->thinmeta();
	}

	if (! -d $thinmeta_dir) {
		mkdir($thinmeta_dir)
			or $self->throw("Failed to create thinmeta directory $thinmeta_dir: $!");
	}

	$args{name} //= ['@all'];

	my $data_vol = $self->get_data_vol();
	my $meta_vol = $self->get_meta_vol();
	my $pool_vol = $self->get_pool_vol();

	my $data_path = $data_vol->get_path();
	if (! -e $data_path) {
		$self->throw("$data_path does not exist. Is $self->{name} active?");
	}

	my $tmeta_tmp;
	my $dump_path = $meta_vol->get_mapper_path() . "-thindump";
	if (-e $dump_path) {
		$tmeta_tmp = ZHive::Device::Disk::DM->new(path => $dump_path);
	}
	else {
		my $meta_size = $meta_vol->getsz();
		$tmeta_tmp = ZHive::Device::Disk::DM::dm_create($meta_vol->get_mapper_name() . "-thindump",
			[0, $meta_size, 'linear', $meta_vol->get_path(), 0]);
	}

	my @vols = $self->lv_list({ include_ids => 1 }, %args);
	foreach my $vol (sort { $b->{dev_id} <=> $a->{dev_id} } @vols) {
		if ($pool_vol->held_metadata()) {
			try {
				$pool_vol->release_metadata_snap();
			};
			catch {
				my $e = $@;
				$e->throw();
			};
		}

		try {
			$pool_vol->reserve_metadata_snap();
		};
		catch {
			my $e = $@;
			$e->throw();
		};

		my $gz_file = "$thinmeta_dir/" . $vol->get_name() . ".gz";

		if (! -e $gz_file) {
			open(my $fh, '>', "$gz_file.tmp")
			or $self->throw("Failed to create $gz_file.tmp: $!");

			my $err;
			popen3([ [ qw(thin_dump -f xml --dev-id), $vol->{dev_id},
				'-m', $tmeta_tmp->get_path() ],
				\&_parse_thin_dump_xml,
				[ 'gzip ' ] ],
				undef, $fh, \$err);

			close($fh);

			# We cannot rely on $? because it is the result of gzip, which is unlikely to fail.
			if ($err) {
				$self->throw("Failed to dump " . $vol->get_name() . ": $err");
			}

			rename("$gz_file.tmp", $gz_file);
		}
	}

	$tmeta_tmp->dm_remove();

	return 1;
}

sub get_meta_vol
{
	my $self = shift;

	if (defined($self->{meta_vol})) {
		return $self->{meta_vol};
	}

	my @table = $self->dm_table();
	my ($major, $minor) = split(':', $table[0]->[3]);

	my $mapper_name = ZHive::Device::Disk::DM::get_mapper_name($major, $minor);

	return $self->{meta_vol} = ZHive::Device::Disk::DM->new(path => "/dev/mapper/$mapper_name");
}

sub get_data_vol
{
	my $self = shift;

	if (defined($self->{data_vol})) {
		return $self->{data_vol};
	}

	my @table = $self->dm_table();
	my ($major, $minor) = split(':', $table[0]->[4]);

	my $mapper_name = ZHive::Device::Disk::DM::get_mapper_name($major, $minor);

	return $self->{data_vol} = ZHive::Device::Disk::DM->new(path => "/dev/mapper/$mapper_name");
}

sub get_pool_vol
{
	my $self = shift;

	return $self;
}

sub get_blocksize
{
	my $self = shift;

	if (defined($self->{blocksize})) {
		return $self->{blocksize};
	}

	my @table = $self->dm_table();
	return $table[0]->[5];
}

sub get_blocksize_bytes
{
	my $self = shift;

	return $self->get_blocksize() * 512;
}


sub get_low_water_mark
{
	my $self = shift;
	if (defined($self->{low_water_mark})) {
		return $self->{low_water_mark};
	}

	my @table = $self->dm_table();
	return $table[0]->[6];
}

sub get_features
{
	my $self = shift;
	if (defined($self->{features})) {
		return @{ $self->{features} };
	}

	my @table = $self->dm_table();
	for (my $i = 8; $i < $table[0]->[7]; $i++) {
		push(@{ $self->{features} }, $table[0]->[$i]);
	}

	return @{ $self->{features} };
}

sub _parse_thin_dump_xml
{
	my $super;
	my $data_block_size;

	while (defined(my $line = <STDIN>))
	{
		my $x = _unxml($line);

		if ($x->{tag} eq 'superblock') {
			$super = $x;
			$data_block_size = $super->{data_block_size} << 9;
		}
		elsif ($x->{tag} eq 'device') {
			# Not useful for this operation
		}
		elsif ($x->{tag} eq 'single_mapping') {
			printf("%lu:%lu:%lu\n",
				$data_block_size*($x->{origin_block}),
				$data_block_size,
				$data_block_size*($x->{data_block})
			);
		}
		elsif ($x->{tag} eq 'range_mapping') {
			printf("%lu:%lu:%lu\n",
				$data_block_size*($x->{origin_begin}),
				$x->{length}*$data_block_size,
				$data_block_size*($x->{data_begin})
			);
		}
		elsif ($x->{tag}) {
			throw("Unknown XML tag when parsing thin_duml XML", data => $x);
		}
	}
}

sub _unxml
{
	my $x = shift;
	my ($tag) = ($x =~ /^\s*<(\w+)/);

	return { tag => '' } if ! defined($tag);

	my %vars = ($x =~ /(\S+)="(\S+)"/g);
	$vars{tag} = $tag;

	return \%vars;
}

sub DESTROY
{
	my $self = shift;

	# In thindump(), popen3 calls _parse_thin_dump_xml() and then
	# exits. This causes DESTROY to be called before we want it to
	# be called. To remedy this, we set $_pid to the parent pid and
	# only run the relevant DESTROY code if it is being called from
	# the parent.
	if ($$ == $_pid && $self->{_reserved_metadata} && $self->held_metadata()) {
		try {
			$self->release_metadata_snap();
		};
		catch {
			my $e = $@;
			$e->throw();
		};
	}
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM::thinpool - Manage DM thinpool


=head1 SYNOPSIS

    use ZHive::Device::Disk::DM::thinpool;

    $thinpool = ZHive::Device::Disk::DM::thinpool->new(path => I<$path>);
    $thinpool->thindump(name => ['@all']);


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item $thinpool->activate();

Activate $thinpool


=item $thinpool->create();

Same as $thinpool->activate();


=item $thinpool->deactivate();

Deactivate $thinpool


=item $thinpool->resize(I<$size>);

Resize $thinpool


=item $thinpool->resize_meta(I<$size>);

Resize the meta volume of $thinpool


=item $thinpool->dm_reload();

Reload the DM table of $thinpool


=item $thinpool->create_thin(I<$dev_id>);

Create DM thin volume of given I<$dev_id>


=item $thinpool->create_snap(I<$dev_id>, I<$origin_id>);

Create a snapshot of the DM thin volume of device ID I<$origin_id> as I<$dev_id>);


=item $thinpool->delete_thin(I<$dev_id>);

Delete the DM thin volume of device ID I<$dev_id>


=item $thinpool->set_transaction_id(I<$curr_id>, I<$new_id>);

Update the transaction ID from I<$curr_id> to I<$new_id>. Providing the
current transaction ID prevents a race.


=item $thinpool->reserve_metadata_snap();

Reserve a copy of the data mapping btree for use by userland.


=item $thinpool->release_metadata_snap();

Release the previously reserved data mapping betree.


=item $thinpool->held_metadata();

Returns 1 if metadata_snap was reserved, otherwise returns 0.


=item $thinpool->thindump(I<%args>);

Dumps the metadata of the thin volumes in $thinpool

Takes the same arguments as L<ZHive>->lv_list() in addition to the
following:

=over 4

=item B<thinmeta_dir> I<directory>

The directory to which to dump the thinmeta. Defaults to
L<ZHive::Config>->paths->thinmeta()

=back


=item my $meta_vol = $thinpool->get_meta_vol();

Returns the meta volume for $thinpool as a L<ZHive::Device::Disk::DM> device


=item my $data_vol = $thinpool->get_data_vol();

Returns the data volume for $thinpool as a L<ZHive::Device::Disk::DM> device


=item my $blocksize = $thinpool->get_blocksize();

Returns the blocksize of $thinpool. LVM calls this chunksize, but it is
documented as blocksize in the kernel documentation thin-provisioning.txt.
This is the allocation size of a single chunk mapped by the DM::thin
metadata. Return value is in sectors.


=item my $blocksize = $thinpool->get_blocksize_bytes();

Calls $thinpool->get_blocksize() and returns the value in bytes.


=item my $low_water_mark = $thinpool->get_low_water_mark();

Returns the low_water_mark of $thinpool


=item my @features = $thinpool->get_features();

Returns an array of the features of $thinpool


=item my $pool = $thinpool->get_pool_vol();

Returns the thin pool object itself. This method exists for API compatibility
with other pool volume types that may have separate pool and volume objects.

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
