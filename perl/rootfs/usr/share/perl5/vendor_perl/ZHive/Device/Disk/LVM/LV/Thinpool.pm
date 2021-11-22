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

package ZHive::Device::Disk::LVM::LV::Thinpool;
use parent 'ZHive::Device::Disk::LVM::LV';

use strict;
use warnings;

use ZHive::Common;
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

	if (! keys(%filters)) {
		throw("Missing filters");
	}

	if (defined($filters{path})) {
		# For some reason, lv_path is empty in the JSON returned
		# by LVS, so we need to conver to lv_full_name instead.
		foreach my $path (@{ $filters{path} }) {
			my $full_name = $path;
			$full_name =~ s!^/dev/!!;
			push(@{ $filters{lv_full_name} }, $full_name);
		}
		delete($filters{path});
	}

	my $base_groupdir = ZHive::Config->paths->groups() . '/thinpool';
	my %fields = map { $_ => 1 }
		(qw(lv_name vg_name data_percent metadata_percent lv_size lv_metadata_size));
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
			defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$lvs)))) {
		my $pool = ZHive::Device::Disk::LVM::LV::Thinpool->new(name => $hash->{lv_name}, vg => $hash->{vg_name});
		$pool->{_status} = $lvs->{$pool->get_name()};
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

sub thindump
{
	# ZHive::Device::Disk::LVM::LV needs to be the parent class, but
	# we also need to call thindump classfully for it to work properly
	ZHive::Device::Disk::DM::thinpool::thindump(@_);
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

	my $txt;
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

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	delete $args{size};

	return ZHive::Device::Disk::LVM::LV::Thin->new(%args, vg => $self->{vg});
}

sub resize_meta
{
	my ($self, $size) = @_;
	
	my $txt;
	popen3([ 'lvextend', '--poolmetadatasize', $size, $self->{vg}->get_name() . '/' . $self->{name} ],
		undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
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

	my @table = $self->dm_table();

	return $table[0]->[5] << 9;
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


sub get_pool_vol {
	my $self = shift;

	return ZHive::Device::Disk::DM::thinpool->new(path => $self->get_mapper_path() . '-tpool');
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

=item my $lvthin = $thinpool->lvcreate(%opts);

Creates and returns a L<ZHive::Device::Disk::LVM::LV::Thin> object. Allowed arguments are:

=over 4

=item name => I<name>

Name of thin volume

=item size => I<size>[BSKMGTPE]

Size of thin volume. Default unit is M.

=back


=item my $chunk_size = $thinpool->get_chunk_size();

Returns the chunksize (in bytes) of $thinpool.


=item my $tmeta = $thinpool->get_meta_vol();

Returns the tmeta of $thinpool as a
L<ZHive::Device::Disk::LVM::LV> object.


=back
