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

package ZHive::Device::Disk::LVM::LV::Thinpool;
use parent 'ZHive::Device::Disk::LVM::LV';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common;
use ZHive::Lock;
use ZHive::Exception;

use POSIX qw(strftime);

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_required
{
	return [ qw/vg name/ ];
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	if ($opts->{type} && lc($opts->{type}) ne 'lvm') {
		return ();
	}

	if (defined($filters{path})) {
		my @paths;
		foreach my $path (@{ $filters{path} }) {
			push(@paths, ZHive::Device::Disk::LVM::LV::resolve_mapper_path($path));
		}
		$filters{path} = \@paths;

		# For some reason, lv_path is empty in the JSON returned
		# by LVS, so we need to convert to lv_full_name instead.
		foreach my $path (@{ $filters{path} }) {
			my $full_name = $path;
			$full_name =~ s!^/dev/!!;
			push(@{ $filters{lv_full_name} }, $full_name);
		}
		delete($filters{path});
	}

	my $base_groupdir = ZHive::Config->paths->groups() . '/thinpool';
	my %fields = map { $_ => 1 }
		(qw(lv_name vg_name data_percent metadata_percent lv_size lv_metadata_size lv_attr));
	my @select = ('lv_layout=pool');

	if ($filters{name}) {
		$filters{lv_name} = $filters{name};
		delete($filters{name});
	}

	$fields{$_} = 1 foreach keys(%filters);

	my @lvs;
	
	try {
		@lvs = ZHive::Device::Disk::LVM::_lvs(
			'--select', join('&&', @select),
			'--options', join(',', keys(%fields)));
	};
	catch {
		my $err = $@;
		$@ = undef;
		throw("Failed to get logical volumes. Perhaps you used an invalid field?",
			data => { error => $err, fields => [ keys(%fields) ] });
	};

	my $lvs = { map { $_->{lv_name} => $_ } @lvs };

	my $h;
	foreach my $filter (keys(%filters)) {
		$h->{$filter} = {
			input => [ keys(%{ { map { $lvs->{$_}->{$filter} => 1 } keys(%$lvs) } }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'Thinpool',
			%$opts,
			defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$lvs)))) {
		my $name = $hash->{lv_name};
		my $pool = ZHive::Device::Disk::LVM::LV::Thinpool->new(name => $hash->{lv_name}, vg => $hash->{vg_name});
		my @attrs = split('', $lvs->{$name}->{lv_attr});
		$lvs->{$name}->{active} = $attrs[4] eq 'a' ? 1 : 0;
		$pool->{_status} = $lvs->{$name};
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

	$opts->{type} = 'lvm';

	my %filters = @args;

	my $include_ids = delete($opts->{include_ids});

	my @vols = ZHive->lv_list($opts, %filters, pool => [ $self->get_name() ]);

	if ($include_ids) {
		my $vg = $self->get_vg();
		my $vgbackup = $vg->get_vgbackup_hash();

		foreach my $vol (@vols) {
			$vol->get_dev_id($vgbackup);
		}
	}

	return @vols;
}

# Estimate pool data usage considering only active non-snapshot thin LVs.
# For each active LV with no origin, approximates physical pool consumption as
# (virtual size * data_percent / 100), then divides by pool size.
sub data_percent_excl_snapshots
{
	my $self = shift;

	my $pool_bytes = eval { $self->get_data_vol()->getsize64() };
	return '' unless $pool_bytes;

	my $vg_name   = $self->get_vg()->get_name();
	my $pool_name = $self->get_name();

	my @lv_data;
	try {
		@lv_data = ZHive::Device::Disk::LVM::_lvs(
			'--units',   'b',
			'--nosuffix',
			'--select',  "vg_name=$vg_name&&pool_lv=$pool_name&&(lv_layout=linear||lv_layout=sparse)",
			'--options', 'lv_name,lv_attr,lv_size,data_percent,origin');
	};
	catch {
		undef($@);
		return '';
	};

	my $used_bytes = 0;
	for my $lv (@lv_data) {
		my @attrs = split('', $lv->{lv_attr});
		next unless $attrs[4] eq 'a';
		next if $lv->{origin} ne '';
		next if $lv->{data_percent} eq '';
		$used_bytes += $lv->{lv_size} * $lv->{data_percent} / 100;
	}

	return sprintf('%.2f', $used_bytes / $pool_bytes * 100);
}

sub lvcreate
{
	my $self = shift;
	my %args = @_;

	$args{activate} //= 1;

	my @activation;
	if ($args{activate}) {
		push(@activation, '--activate', 'y');
	}
	else {
		push(@activation,
			'--activate', 'n',
			'--setactivationskip', 'y');
	}

	delete($args{activate});

	my $thinpool = $self->{vg}->get_name() . '/' . $self->{name};

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ 'lvcreate',
			'--autobackup', 'n',
			'--name', $args{name},
			'--thinpool', $thinpool,
			'--virtualsize', $args{size},
			@activation
 		],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	delete $args{size};

	return ZHive::Device::Disk::LVM::LV::Thin->new(%args, vg => $self->{vg});
}

sub resize_meta
{
	my ($self, $size) = @_;

	my $vg_and_pool = $self->{vg}->get_name() . '/' . $self->{name};

	my $pvs = $self->get_meta_pvs();
	my $pv;
	if (scalar(keys(%$pvs)) > 1) {
		print STDERR "Warning: The metadata for $vg_and_pool is on multiple PVs: " . join(',', keys(%$pvs)) . "\n";
	}
	else {
		$pv = (keys(%$pvs))[0];
	}

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');
	
	my $txt;

	$lock->lock();
	popen3([ 'lvextend', '--poolmetadatasize', $size, $vg_and_pool, defined($pv) ? $pv : () ],
		undef, \$txt, \$txt);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	return 1;
}

sub thindump
{
	# ZHive::Device::Disk::LVM::LV needs to be the parent class, but
	# we also need to call thindump classfully for it to work properly
	return ZHive::Device::Disk::DM::Thinpool::thindump(@_);
}

sub get_lv_by_name
{
	my ($self, $name) = @_;

	return ZHive::Device::Disk::LVM::LV::Thin->list(
		lv_name => [ $name ],
		pool_lv => [ $self->get_name() ]
	);
}

sub get_chunk_size
{
	my $self = shift;

	my $pool = $self->get_pool_vol();
	return $pool->get_blocksize_bytes();
}

sub get_meta_vol
{
	my $self = shift;

	return ZHive::Device::Disk::DM->new(path => $self->get_mapper_path() . '_tmeta');
}

sub get_data_vol
{
	my $self = shift;

	return ZHive::Device::Disk::DM->new(path => $self->get_mapper_path() . '_tdata');
}


sub get_pool_vol
{
	my $self = shift;

	return ZHive::Device::Disk::DM::Thinpool->new(path => $self->get_mapper_path() . '-tpool');
}

sub get_meta_pvs
{
	my $self = shift;

	my $meta_vol = $self->get_meta_vol();

	my %h;

	my @devices = ZHive::Device::Disk::LVM::_lvs(qw/--all -o devices/, $meta_vol->get_path());
	foreach my $device (@devices) {
		if ($device->{devices} =~ m!^(/.+)\((\d+)\)!) {
			push(@{ $h{$1} }, $2);
		}
		
	}

	return \%h;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::LV::Thinpool - Manage an LVM thinpool


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::LV::Thinpool;

    $thinpool = ZHive::Device::Disk::LVM::LV::Thinpool->new(vg => $vg, name => $name);
    $lvthin = $thinpool->lvcreate(name => $name, size => $size);


=head2 Parent

L<ZHive::Device::Disk::LVM::LV>


=head2 Methods

=over 4

=item my @pools = ZHive::Device::Disk::LVM::LV::Thinpool->list(%filters);

Returns a list of L<ZHive::Device::Disk::LVM::LV::Thinpool> objects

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

=item B<path> => [ 'I</dev/vg/pool1>'[, 'I</dev/vg/pool2>', ...] ]

Filters pools based on the array of paths.

=item B<vg_name> => [ 'I<vg1>'[, 'I<vg2>', ...] ]

Filters pools based on the array of vgs 

=back


=item my @lvs = $thinpool->lv_list(%filters);

Returns a list of L<ZHive::Device::Disk::LVM::LV::Thin> objects

%filters are the same as L<ZHive>->lv_list() with the addition of the
following filter option:

=over 4

=item I<include_ids> 1|0

Include the DM device ID for each returned thin volume. Defaults to 0

=back


=item my $pct = $thinpool->data_percent_excl_snapshots();

Estimates the Data% of $thinpool as if no snapshots existed. Queries
active non-snapshot LVs only (identified by an empty C<origin> field)
and approximates physical pool consumption as C<lv_size * data_percent
/ 100> per LV. Returns the summed usage as a percentage of pool size,
or C<''> if pool size is unavailable.


=item my $lvthin = $thinpool->lvcreate(%opts);

Creates and returns a L<ZHive::Device::Disk::LVM::LV::Thin>
object. Allowed arguments are:

=over 4

=item B<name> I<name>

Name of thin volume

=item B<size> I<size>[m|UNIT]

Size of thin volume

=item B<activate> I<1>|I<0>

Whether or not to active the volume on creation. Defaults to 1

=back


=item $thinpool->resize_meta($size);

Resize the metadata of $thinpool. Format for $size is [+]I<size>[m|UNIT]


=item $thinpool->thindump(%opts);

Dumps the metadata of the thin volumes in $thinpool

See thindump() in L<ZHive::Device::Disk::DM::Thinpool> for options


=item my $thin = $thinpool->get_lv_by_name($name);

Returns the L<ZHive::Device::Disk::LVM::LV::Thin> object for $name if
one exists


=item my $chunk_size = $thinpool->get_chunk_size();

Returns the chunk size of $thinpool


=item my $metavol = $thinpool->get_meta_vol();

Returns the L<ZHive::Device::Disk::DM> object of the metadata volume
for $thinpool


=item my $datavol = $thinpool->get_data_vol();

Returns the L<ZHive::Device::Disk::DM> object of the data volume
for $thinpool


=item my $poolvol = $thinpool->get_pool_vol();

Returns the L<ZHive::Device::Disk::DM::Thinpool> object of the pool volume
for $thinpool


=item my $pvs = $thinpool->get_meta_pvs();

Returns a hashref of (/path/to/dev -> blocks) for all physical volumes
the tmeta is contained on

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
