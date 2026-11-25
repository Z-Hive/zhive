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

package ZHive::Device::Disk::LVM::VG;
use parent 'ZHive::Object';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common;
use ZHive::Exception;
use ZHive::Lock;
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

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/lvcreate --autobackup n/,
			'--name', $args{name},
			'--size', $args{size},
			$self->{name},
			$args{pvs} ? map { ref($_) ? $_->get_path() : $_ } @{ $args{pvs} } : (),
		],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	delete($args{size});
	delete($args{pvs});

	return ZHive::Device::Disk::LVM::LV->new(%args, vg => $self);
}

sub delete
{
	my ($self, %args) = @_;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/vgremove/,
			$args{force} ? ('--force') : ('-qq'),
			$self->{name}
		],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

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

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $err;

	$lock->lock();
	my $ext_size = popen3([ 'vgs', $self->{name}, qw/-o vg_extent_size --noheading --units k/ ],
		undef,
		undef,
		\$err
	);
	$lock->unlock();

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

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $err;

	$lock->lock();
	my $json = popen3([ 'pvs', '-o', 'pv_name,vg_name', qw/--reportformat json/ ],
		undef,
		undef,
		\$err
	);
	$lock->unlock();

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

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	$lock->lock();
	popen3(['vgcfgbackup', '--file', $tmp, $self->get_name()]);
	$lock->unlock();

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
		$line =~ s/([^\{\[])$/$1,/;
		$line =~ s/=/=>/;
		$line =~ s/(\S+) \{/"$1" => {/;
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
