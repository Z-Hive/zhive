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

package ZHive::Device::Disk::LVM::VG;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk::LVM;
use ZHive::Device::Disk::LVM::PV;
use ZHive::Device::Disk::LVM::LV;
use ZHive::Device::Disk::LVM::LV::Thin;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
	};
}

sub _class_vars_required
{
	return [ qw/name/ ];
}

# Our parent is not ZHive::Device::Disk so we must define our own:
sub _api_local
{
	return {
		get_name => 1,
		get_path => 1
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub lvcreate
{
	my ($self, %args) = @_;

	my $txt;
	popen3(
		[ qw/lvcreate --autobackup n/,
			'--name', $args{name},
			'--size', $args{size},
			$self->{name},
			$args{pvs} ? map { $_->get_path() } @{ $args{pvs} } : (),
		],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	delete($args{size});
	delete($args{pvs});

	return ZHive::Device::Disk::LVM::LV->new(%args, vg => $self);
}

sub pool_add
{
	my ($self, %args) = @_;

	my @meta_pvs;
	if ($args{meta_pv}) {
		push(@meta_pvs, $args{meta_pv});
	}
	else {
		@meta_pvs = @{ $args{pvs} };
	}

	my $data_lv = $self->lvcreate(size => $args{poolsize}, name => $args{poolname}, pvs => $args{pvs});
	my $meta_lv = $self->lvcreate(size => $args{metasize}, name => "$args{poolname}_meta", pvs => \@meta_pvs);

	$data_lv->lvconvert({
			type => 'thin-pool',
			poolmetadata => $meta_lv,
			chunksize => $args{chunksize}
		}
	);

	return ZHive::Device::Disk::LVM::LV::Thinpool->new(vg => $self, name => $args{poolname});
}

sub delete
{
	my ($self, %args) = @_;

	my $txt;
	popen3(
		[ qw/vgremove/,
			$args{force} ? ('--force') : ('-qq'),
			$self->{name}
		],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return 1;
}

sub get_name
{
	my $self = shift;

	return $self->{name};
}

sub get_path
{
	my $self = shift;

	return "/dev/$self->{name}";
}

sub get_lv_by_name
{
	my $self = shift;
	my $lv_name = shift;

	return undef if not $lv_name;

	my $vg_name = $self->{name};
	if ($lv_name =~ m!(^[^/]+)/([^/]+)$!) {
		$vg_name = $1;
		if ($vg_name ne $self->{name}) {
			$self->throw("Volume group $self->{name} is not the same as the volume group for the LV requested: $lv_name");
		}
		$lv_name = $2;
	}

	my $lv_class = eval { ZHive::Device::Disk::LVM->detect_class(path => "$vg_name/$lv_name") };
	undef $@;
	
	if (defined($lv_class)) {
		my $lv = $lv_class->new(name => $lv_name, vg => $self);

		return $lv;
	}

	return undef;
}

sub get_extent_size_kb
{
	my $self = shift;

	my $err;
	my $ext_size = popen3([ 'vgs', $self->{name}, qw/-o vg_extent_size --noheading --units k/ ],
		undef,
		undef,
		\$err
	);

	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	chomp($ext_size);
	$ext_size =~ s/\..*$//;
	$ext_size =~ s/^\s+//;

	return $ext_size;
}

sub get_pvs
{
	require JSON;

	my $self = shift;

	my $err;
	my $json = popen3([ 'pvs', '-o', 'pv_name,vg_name', qw/--reportformat json/ ],
		undef,
		undef,
		\$err
	);

	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	my $h = JSON::from_json($json);
	my @pvs = @{ $h->{report}[0]->{pv} };

	my @ret;
	foreach my $pv (@pvs) {
		if ($pv->{vg_name} eq $self->{name}) {
			push(@ret, ZHive::Device::Disk::LVM::PV->new(path => $pv->{pv_name}));
		}
	}

	return @ret;
}

sub get_vgbackup_hash
{
	require File::Temp;

	my $self = shift;

	my ($fh, $tmp) = File::Temp::tempfile();
	close($fh);

	popen3(['vgcfgbackup', '--file', $tmp, $self->get_name()]);
	if (($? >> 8) != 0) {
		$self->throw("Failed to get vgbackup: $!");
	}

	open($fh, '<', $tmp)
		or $self->throw("Failed to open vgbackup: $!");

	my $line;
	my $o = '';
	while (defined($line = <$fh>)) {
		chomp($line);
		next if not $line;
		$line =~ s/\s*#.*$//;
		$line =~ s/([^{\[])$/$1,/;
		$line =~ s/=/=>/;
		$line =~ s/(\S+) {/"$1" => {/;
		$o .= $line;
	}

	close($fh);
	unlink($tmp);

	my $ret = eval("{$o}")
		or $self->throw("Failed to create hash from vgbackup: $!");

	return $self->{_vgbackup} = $ret;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::VG - manage LVM volume group


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::VG;

    $vg = ZHive::Device::Disk::LVM::VG->new(name => $name);


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $lv = $vg->lvcreate(%args);

Create a new L<ZHive::Device::Disk::LVM::LV> object and returns it

Arguments:

=over 4

=item B<name> I<name>

Name of the logical volume

=item B<size> I<size>[m|UNIT]

Size of the logcal volume

=item B<pvs> I<$arrayref>

An arrayref of L<ZHive::Device::Disk::LVM::PV> objects to put the
LV extents on

=back


=item my $thinpool = $vg->pool_add(%args);

Create a thinpool on $vg. Returns a
L<ZHive::Device::Disk::LVM::LV::Thinpool> object

Aguments:

=over 4

=item B<poolname> I<name>

Name of the thinpool

=item B<poolsize> I<size>[m|UNIT]

Size of the thinpool

=item B<metasize> I<size>[m|UNIT]

Size of the metadata

=item B<chunksize> I<size>[k|UNIT]

Chunksize of the thinpool

=item B<pvs> I<$arrayref>

Array ref of L<ZHive::Device::Disk::LVM::PV> objects to use for
the thinpool

=item B<meta_pv> I<$arrayref>

Array ref of L<ZHive::Device::Disk::LVM::PV> objects to use for the meta
volume. Defaults to B<pvs>

=back


=item $vg->delete(%args);

Deletes $vg

Arguments:

=over 4

=item B<force> I<1>|I<0>

Force deletion of $vg. This is usefull if the VG contains volumes and
you want to delete $vg and all volumes under it. Will fail if any volumes
are active and in use

=back


=item my $name = $vg->get_name();

Returns the name of $vg


=item my $path = $vg->get_path();

Returns the path of $vg


=item my $lv = $vg->get_lv_by_name($name);

Returns an LV object of the name B<$name>


=item my $ext_size = $vg->get_extent_size_kb();

Returns the extend size in kb


=item my @pvs = $vg->get_pvs();

Returns an array of L<ZHive::Device::Disk::LVM::PV> objects


=item my $vg_backup = $vg->get_vgbackup_hash()

Returns a hash of a vgcfgbackup for $vg

=back
