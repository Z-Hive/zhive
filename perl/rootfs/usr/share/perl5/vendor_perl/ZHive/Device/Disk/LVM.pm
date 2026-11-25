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

package ZHive::Device::Disk::LVM;

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common qw/popen3/;
use ZHive::Exception;
use ZHive::Lock;
use ZHive::Device::Disk::LVM::LV;
use ZHive::Device::Disk::LVM::LV::Thin;
use ZHive::Device::Disk::LVM::LV::Thinpool;

################################################################################
### Class Methods ##############################################################
################################################################################

sub detect_class
{
	my ($class, %args) = @_;

	my $lv;
	if (ref($args{path}) eq 'HASH') {
		$lv = $args{path};
	}
	else {
		my @json;

		# Use VG/LV notation rather than the device path; the path form
		# requires an active device node, while VG/LV reads LVM metadata
		# directly and works regardless of activation state.
		my $lv_ref = $args{path};
		if ($lv_ref =~ m{^/dev/(?!mapper/)([^/]+)/([^/]+)$}) {
			$lv_ref = "$1/$2";
		}

		try {
			@json = _lvs('-o', 'lv_name,lv_layout,vg_name', $lv_ref);
		};

		if (! @json) {
			return undef;
		}

		$lv = $json[0];
	}

	my $layout = $lv->{lv_layout};
	if (! defined($layout)) {
		return undef;
	}

	$class = undef;
	$class = 'ZHive::Device::Disk::LVM::LV' if ($layout eq 'linear');
	$class = 'ZHive::Device::Disk::LVM::LV::Thin' if ($layout eq 'thin,sparse');
	$class = 'ZHive::Device::Disk::LVM::LV::Thinpool' if ($layout eq 'thin,pool');

	return $class;
}

sub pvcreate
{
	my ($class, $opts, $disk) = @_;

	if (ref($opts) ne 'HASH') {
		$disk = $opts;
		$opts = {};
	}

	my $path = ref($disk) ? $disk->get_path() : $disk;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/pvcreate --force --yes/,
			$opts->{metadatasize} ? ('--metadatasize', $opts->{metadatasize}) : (),
			$opts->{dataalignment} ? ('--dataalignment', $opts->{dataalignment}) : (),
			$opts->{dataalignmentoffset} ? ('--dataalignmentoffset', $opts->{dataalignmentoffset}) : (),
			$path
		],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if ($? >> 8) {
		throw("pvcreate returned error: $txt", data => [ $opts, $disk ]);
	}

	return ZHive::Device::Disk::LVM::PV->new(path => $path);
}

sub vgcreate
{
	my ($class, $opts, @pvs) = @_;

	if (! defined($opts->{name})) {
		throw("Missing required argument name.");
	}

	my @paths = map { ref($_) ? $_->get_path() : $_ } @pvs;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/vgcreate --force --yes/,
			$opts->{autobackup} ? ('--autobackup', $opts->{autobackup}) : (),
			$opts->{metadatasize} ? ('--metadatasize', $opts->{metadatasize}) : (),
			$opts->{dataalignment} ? ('--dataalignment', $opts->{dataalignment}) : (),
			$opts->{dataalignmentoffset} ? ('--dataalignmentoffset', $opts->{dataalignmentoffset}) : (),
			$opts->{name}, @paths
		],
		undef, \$txt, \$txt
	);
	$lock->unlock();

	if ($? >> 8) {
		throw("vgcreate returned error: $txt", data => [ $opts, \@pvs ]);
	}

	return ZHive::Device::Disk::LVM::VG->new(name => $opts->{name});
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

# Process-lifetime cache keyed by the exact lvs argument list; invalidated by
# any operation that creates, deletes, or structurally modifies an LV.
my %_lvs_cache;

sub _lvs_invalidate
{
	%_lvs_cache = ();
}

sub _lvs
{
	require JSON;

	my @args = @_;

	my $cache_key = join("\0", @args);
	return @{ $_lvs_cache{$cache_key} } if exists($_lvs_cache{$cache_key});

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my ($json, $err);

	$lock->lock();
	popen3([ qw/lvs --reportformat json/, @args ],
			undef, \$json, \$err);
	$lock->unlock();

	if ($? >> 8) {
		throw("lvs returned error: $err", data => \@args);
	}

	my $json_out;

	try {
		$json_out = JSON::from_json($json);
	};
	catch {
		throw("Invalid JSON from lvs: $json: $@", data => \@args);
	};

	my @result = @{ $json_out->{report}[0]->{lv} };
	$_lvs_cache{$cache_key} = \@result;

	return @result;
}

sub _vgs
{
	require JSON;

	my @args = @_;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my ($json, $err);

	$lock->lock();
	popen3([ qw/vgs --reportformat json/, @args ],
			undef, \$json, \$err);
	$lock->unlock();

	if ($? >> 8) {
		throw("vgs returned error: $err", data => \@args);
	}

	my $json_out;

	try {
		$json_out = JSON::from_json($json);
	};
	catch {
		throw("Invalid JSON from vgs: $json: $@", data => \@args);
	};

	return @{ $json_out->{report}[0]->{vg} };
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM - Manage LVM logical volumes


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM;

    $lv = ZHive::Device::Disk::LVM->detect_class(path => $path);


=head2 Methods

=over 4

=item my $class = ZHive::Device::Disk::LVM->detect_class(path => $path);

Returns the class of the logical volume $path

Supported classes:

=over 4

=item L<ZHive::Device::Disk::LVM::LV>

=item L<ZHive::Device::Disk::LVM::LV::Thin>

=item L<ZHive::Device::Disk::LVM::LV::Thinpool>

=back

=item my $pv = ZHive::Device::Disk::LVM->pvcreate({ %opts }, $disk_path);

Returns a ZHive::Device::Disk::LVM::PV object

Options:

=over 4

=item B<dataalignment> I<size>[k|UNIT]

Align the start of the data to a multiple of this number

=item B<dataalignmentoffset> I<size>[k|UNIT]

Shift the start of the data area by this additional offset

=item B<metadatasize> I<size>[m|UNIT]

The approximate amount of space used for each VG metadata area. The size
may be rounded

=back

=item my $vg = ZHive::Device::Disk::LVM->vgcreate({ %opts }, $pv1[, $pv2, ...]);

Returns a ZHive::Device::Disk::LVM::VG object

$pvN can be either a PV path or PV object

Required options:

=over 4

=item B<name> I<name>

The name of $vg

=back

Optional:

=over 4

=item B<autobackup> I<y>|I<n>

Specifies if metadata should be backed up automatically after a
change. Default is I<y>

=item B<dataalignment> I<size>[k|UNIT]

Align the start of the data to a multiple of this number

=item B<dataalignmentoffset> I<size>[k|UNIT]

Shift the start of the data area by this additional offset

=item B<metadatasize> I<size>[m|UNIT]

The approximate amount of space used for each VG metadata area. The size
may be rounded

=back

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
