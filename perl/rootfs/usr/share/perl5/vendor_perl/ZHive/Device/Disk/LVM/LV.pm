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

package ZHive::Device::Disk::LVM::LV;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common;
use ZHive::Exception;
use ZHive::Lock;
use ZHive::Device::Disk::LVM;
use ZHive::Device::Disk::LVM::VG;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
		vg		=> 'ZHive::Device::Disk::LVM::VG',
	};
}

sub _class_vars_required
{
	return [ qw/name vg/ ];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (defined($args{path}) && $args{path} =~ m!/dev/+([^/]+)/+([^/]+)$!) {
		$args{vg} //= $1;
		$args{name} //= $2;
	}

	if (! ref($args{vg})) {
		# If $args{vg} is 'mapper', that's because the
		# /dev/mapper/vg-lv format was used. we want to parse the
		# vg and lv from the name.
		if ($args{vg} eq 'mapper') {
			my $temp = $args{name};
			$temp =~ s!--!/!g;
			($args{vg}, $args{name}) = split('-', $temp);
			$args{vg} =~ s!/!-!g;
			$args{name} =~ s!/!-!g;
		}

		$args{vg} = ZHive::Device::Disk::LVM::VG->new(name => $args{vg});
	}

	$args{path} = "/dev/" . $args{vg}->get_name() . "/$args{name}";

	return $class->SUPER::new(%args);
}

sub list
{
	require ZHive::Device::Disk::LVM::LV::Thin::Snapshot;

	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my @paths;
	foreach my $path (@{ $filters{path} }) {
		push(@paths, resolve_mapper_path($path));
	}
	if (delete($filters{path})) {
		$filters{path} = \@paths;
	}

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_tag = delete($filters{snap_tag});
	my $snap_name = delete($filters{snap_name});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});

	if ($snap_date && ! ref($snap_date)) {
		$snap_date = ZHive::Date->new(date => $snap_date);
	}
	if ($snap_date_min && ! ref($snap_date_min)) {
		$snap_date_min = ZHive::Date::Partial->new(date => $snap_date_min);
	}
	if ($snap_date_max && ! ref($snap_date_max)) {
		$snap_date_max = ZHive::Date::Partial->new(date => $snap_date_max);
	}

	my $is_snapshot = (
		defined($snap_date) ||
		defined($snap_date_min) ||
		defined($snap_date_max) ||
		defined($snap_tag) ||
		defined($snap_name)
	);

	my $base_groupdir = ZHive::Config->paths->groups() . '/lv';
	my %fields = map { $_ => 1 } (qw(lv_name vg_name lv_layout lv_attr data_percent lv_size pool_lv origin));
	my @select = ('(lv_layout=linear||lv_layout=sparse)');

	if (defined($filters{name})) {
		$filters{lv_name} = delete($filters{name});
	}

	if (defined($filters{path})) {
		$filters{lv_path} = delete($filters{path});
	}

	if (defined($filters{pool})) {
		$filters{pool_lv} = delete($filters{pool});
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

	my $lvs;
	foreach my $lv (@lvs) {
		my $name = $lv->{lv_name};

		my @attrs = split('', $lv->{lv_attr});
		$lv->{active} = $attrs[4] eq 'a' ? 1 : 0;

		my @snapshot = eval { ZHive::Device::Disk::_snapshot_name_parse($name) };
		undef($@);
		if ($is_snapshot) {
			if (scalar(@snapshot) == 3) {
				my $match = ZHive::Device::Disk::_snapshot_name_match({
						date => $snap_date,
						tag => $snap_tag,
						name => $snap_name,
						date_min => $snap_date_min,
						date_max => $snap_date_max
					},
					$name);

				if ($match) {
					$lvs->{$name} = $lv;
				}
			}
		}
		else {
			$lvs->{$name} = $lv;
		}
	}

	my $h;
	foreach my $filter (keys(%filters)) {
		next unless @{ $filters{$filter} };
		$h->{$filter} = {
			input => [ keys(%{ { map { $lvs->{$_}->{$filter} => 1 } keys(%$lvs) } }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'LV',
			%$opts,
			defined($opts->{validate_filters}) ? (validate_filters => $opts->{validate_filters}) : ()
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$lvs)))) {
		my $class;
		if ($hash->{lv_layout} eq 'linear') {
			$class = 'ZHive::Device::Disk::LVM::LV';
		}
		elsif ($hash->{lv_layout} eq 'thin,sparse') {
			if ($is_snapshot) {
				$class = 'ZHive::Device::Disk::LVM::LV::Thin::Snapshot';
			}
			else {
				$class = 'ZHive::Device::Disk::LVM::LV::Thin';
			}
		}
		else {
			throw("Unknown layout '$hash->{lv_layout}' for LV $hash->{lv_name}.", data => $hash);
		}

		my $lv = $class->new(name => $hash->{lv_name}, vg => $hash->{vg_name});
		$lv->{_status} = $lvs->{$lv->get_name()};

		push(@ret, $lv);
	}

	if ($get_orphans) {
		my @vm_snapshots = ZHive::VM::Snapshot->list(name => ['@all']);
		@ret = ZHive::get_orphans({ lv_snapshot_orphans => 1 }, \@ret, \@vm_snapshots);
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

sub lvconvert
{
	my ($self, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3(
		[ qw/lvconvert --force --yes/,
			$opts->{type} ? ('--type', $opts->{type}) : (),
			$opts->{poolmetadata} ? ('--poolmetadata', $opts->{poolmetadata}->get_path()) : (),
			$opts->{chunksize} ? ('--chunksize', $opts->{chunksize}) : (),
			$opts->{zero} ? ('--zero', $opts->{zero}) : (),
			$self->get_path(),
			#@args # Passing args could lead to the exploitation of lvconvert, so implement only if needed.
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

# Rename will use tags and dates to rename a volume to something like
# 2017-04-05_11-56-15_manual_vm-template unless "name" is passed as an
# argument, in which case it uses that name exactly.
sub rename
{
	my ($self, %args) = @_;

	my $name = $args{name};
	if (!defined($name)) {
		$name = ZHive::Device::Disk::_snapshot_name(name => $self->{name}, %args);
	}
	elsif (defined($args{tag}) || defined($args{date})) {
		$self->throw("You cannot pass a name with a date and tag since name overrides the name.");
	}

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3([ 'lvrename', '-An', $self->{vg}->get_name() . '/' . $self->{name}, $name ],
		undef, \$txt, \$txt);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	$self->{name} = $name;
	$self->{path} = '/dev/' . $self->{vg}->get_name() . "/$name";

	return 1;
}

sub resize
{
	my ($self, $size) = @_;

	return 1 if ! $size;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3([ 'lvresize', '-An', '-L', $size, $self->{vg}->get_name() . '/' . $self->{name} ],
		undef, \$txt, \$txt);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	return 1;
}

sub activate
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	if ($ll_dev) {
		$ll_dev->activate();
	}

	return $self->_lvchange(activate => 1, skipactive => 0);
}

sub deactivate
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	if ($ll_dev) {
		$ll_dev->deactivate();
	}

	return $self->_lvchange(activate => 0, skipactive => 1);
}

sub delete
{
	my $self = shift;

	my $txt = popen('lvremove', '-An', '--force', $self->{vg}->get_name() . '/' . $self->{name});

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	return 1;
}

sub get_vg
{
	my $self = shift;

	return $self->{vg};
}

# See `man lvs` under lv_attr for what each element indicates
sub get_attrs
{
	my $self = shift;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my ($out, $err);

	$lock->lock();
	popen3([ qw/lvs -o lv_attr --noheading/, $self->get_path() ], undef, \$out, \$err);
	$lock->unlock();

	if ($? >> 8) {
		$self->throw("Failed to get attributes", data => { ouput => $out, error => $err });
	}

	chomp($out);
	$out =~ s/ //g;

	return split('', $out);
}

sub get_mapper_name
{
	my $self = shift;

	my $name = $self->get_name();
	my $vg_name = $self->get_vg->get_name();

	$name =~ s/-/--/g;
	$vg_name =~ s/-/--/g;

	return "$vg_name-$name"
}

sub get_mapper_path
{
	my $self = shift;

	return "/dev/mapper/" . $self->get_mapper_name();
}

sub is_active
{
	my $self = shift;

	my @attrs = $self->get_attrs();

	return 1 if ($attrs[4] eq 'a');

	return 0;
}

sub status
{
	my ($self, %opts) = @_;

	$opts{cache} //= 1;
	if ($opts{cache} && $self->{_status}) {
		return $self->{_status};
	}

	my @hash = ZHive::Device::Disk::LVM::_lvs(
		'--select', 'lv_name=' . $self->get_name() . '&&vg_name=' . $self->get_vg()->get_name(),
		'--options', 'lv_all');

	return $self->{_status} = $hash[0];
}

sub resolve_mapper_path
{
	my $mapper_path = shift;

	my $path = $mapper_path;
	if ($mapper_path =~ /mapper\//) {
		$path =~ s!^(/dev/)?mapper/!!;
		$path =~ s!--!/!g;
		my ($vg, $name) = split('-', $path);
		$vg =~ s!/!-!g;
		$name =~ s!/!-!g;
		$path = "/dev/$vg/$name";
	}

	return $path;
}

# TODO: Activate must set the minor!
sub _lvchange
{
	my $self = shift;
	my %args = @_;

	my @flags;

	if (defined($args{ignoreskip})) {
		if ($args{ignoreskip} == 1) {
			push @flags, '-K';
		}
		elsif ($args{ignoreskip} =~ m/^[01]$/) {
			$self->throw("Invalid option for ignoreskip: " . $args{ignoreskip});
		}
	}
	if (defined($args{skipactive})) {
		if ($args{skipactive} == 1) {
			push @flags, '-ky';
		}
		elsif ($args{skipactive} == 0) {
			push @flags, '-kn';
		}
		else {
			$self->throw("Invalid option for skipactive: " . $args{skipactive});
		}
	}
	if (defined($args{activate})) {
		if ($args{activate} == 1) {
			push @flags, '-ay';
		}
		elsif ($args{activate} == 0) {
			push @flags, '-an';
		}
		else {
			$self->throw("Invalid option for activate: " . $args{activate});
		}
	}

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	$lock->lock();
	my $txt = popen('lvchange', @flags, $self->{vg}->get_name() . '/' . $self->{name});
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	ZHive::Device::Disk::LVM::_lvs_invalidate();

	return 1;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub snapshot
{
	my $self = shift;

	$self->throw(
		$self->{vg}->get_name() . "/" . $self->{name} .
		" is an LV and does not support snapshotting.");
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::LV - Manage LVM volumes


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::LV;

    $lv = ZHive::Device::Disk::LVM::LV->new(name => $name, vg => $vg);

    $lv->rename(name => $newname);


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item my @list = ZHive::Device::Disk::LVM::LV->list(%filters);

Returns a list of LVM::LV and LVM::LV::Thin objects

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])


Filters:

=over 4

=item B<name> [ 'I<name1>'[, 'I<name2>', ...] ]

Filters LVs on the array of names. Supports groups

=item B<path> [ 'I<path1>'[, 'I<path2>', ...] ]

Filters LVs on the array of paths

=item B<pool> [ 'I<pool1>'[, 'I<pool2>', ...] ]

Filters LVs on the array of pools

=item B<orphans> I<0>|I<1>

Returns snapshots that are not in any VM snapshots. Defaults to I<0>

=item B<snap_date> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_min> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_max> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_tag> I<tag>

Returns only snapshots with the provided tag

=item B<snap_name> I<name>

This is the name of a volume without the date and tag

=back


=item $lv->lvconvert({ %opts });

Convert $lv

Options:

=over 4

=item B<type> I<type>

Type of conversion. Currently only supports C<thin-pool>

=item B<poolmetadata>

Path to the LV for thinpool's metadata

=item B<chunksize> I<size>[k|UNIT]

Chunksize for the thinpool

=back


=item $lv->rename(%args);

Rename $lv

Arguments:

=over 4

=item B<date> I<date>

Override the date with a L<ZHive::Date> object

=item B<tag> I<tag>

The tag of the snapshot. Defaults to C<manual>

=item B<name> I<name>

New name for $lv. Mutually exclusive with C<date> and C<tag>

=back


=item $lv->resize($size);

Resize the $lv. $size format is [+]I<size>[m|UNIT]


=item $lv->activate();

Activate $lv


=item $lv->deactivate();

Deactivate $lv


=item $lv->delete();

Delete $lv and invalidate the object


=item my $vg = $lv->get_vg();

Return the L<ZHive::Device::Disk::LVM::VG> object of $lv


=item my @attrs = $lv->get_attrs();

Returns the list of attributes of $lv. see L<lvs(8)> for more information


=item my $mapper_name = $lv->get_mapper_name();

Returns the <vg>-<lv> mapper name for $lv


=item my $mapper_path = $lv->get_mapper_path();

Returns the /dev/mapper/<vg>-<lv> path for $lv


=item my $active = $lv->is_active();

Returns 1 if active, 0 if not


=item my $status = $lv->status();

Returns hash of basic information obtainable through L<lvs>


=item my $path = ZHive::Device::Disk::LVM::LV::resolve_mapper_path($mapper_path);

Returns the LV path given the mapper path for the LV.


=item my $path = $lv->get_path();

Returns the path of $lv. If the path does not exist (e.g. an inactive
logical volume or thinpool meta volume), returns $lv->get_mapper_path()
instead

=back

See L<ZHive::Device::Disk::DM> for more methods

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
