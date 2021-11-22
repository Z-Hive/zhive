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

package ZHive::Device::Disk::LVM::LV;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

use ZHive::Common;
use ZHive::Exception;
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

	if (defined($args{path}) && $args{path} =~ m!/dev/([^/]+)/([^/]+)$!) {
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

	return $class->SUPER::new(%args, major => 253);
}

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

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_tag = delete($filters{snap_tag});
	my $snap_name = delete($filters{snap_name});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});
	my $name_regex = delete($filters{name_regex});

	my $check_snap = (
		defined($snap_date) ||
		defined($snap_date_min) ||
		defined($snap_date_max) ||
		defined($snap_tag) ||
		defined($snap_name)
	);

	my $base_groupdir = ZHive::Config->paths->groups() . '/lv';
	my %fields = map { $_ => 1 } (qw(lv_name vg_name lv_layout data_percent lv_size pool_lv));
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
		if ($name_regex && $name !~ $name_regex) {
			next;
		}

		my @snapshot = eval { ZHive::Device::Disk::_snapshot_name_parse($name) };
		undef($@);
		if ($check_snap) {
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
			$class = 'ZHive::Device::Disk::LVM::LV::Thin';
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

	my $txt;
	popen3(
		[ qw/lvconvert --force --yes/,
			$opts->{type} ? ('--type', $opts->{type}) : (),
			$opts->{poolmetadata} ? ('--poolmetadata', $opts->{poolmetadata}->get_path()) : (),
			$opts->{chunksize} ? ('--chunksize', $opts->{chunksize}) : (),
			$self->get_path(),
			#@args # Passing args could lead to the exploitation of lvconvert, so implement only if needed.
		],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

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

	my $txt;
	popen3([ 'lvrename', '-An', $self->{vg}->get_name() . '/' . $self->{name}, $name ],
		undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	$self->{name} = $name;

	return 1;
}

sub resize
{
	my ($self, $size) = @_;

	return 1 if ! $size;

	my $txt;
	popen3([ 'lvresize', '-An', '-L', $size, $self->{vg}->get_name() . '/' . $self->{name} ],
		undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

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

	my $attrs = popen(qw/lvs -o lv_attr --noheading/, $self->get_path());
	chomp($attrs);
	$attrs =~ s/ //g;

	return split('', $attrs);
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

	my $txt = popen('lvchange', @flags, $self->{vg}->get_name() . '/' . $self->{name});

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return 1;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub get_path
{
	my $self = shift;

	my $path = $self->SUPER::get_path();

	return $path;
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

=item $lv->lvconvert(\%opts);

Convert $lv. Currently allowed options are:

=over 4

=item I<type>

Type of conversion. Currently only supports 'thin-pool'.

=item I<poolmetadata>

Path to the LV for thinpool's metadata.

=item I<chunkasize>

Chunksize for the thinpool.

=back


=item $lv->rename(%args);

Rename $lv. Allowed arguments are:

=over 4

=item I<date>

Override the date with a L<ZHive::Date> object.

=item I<tag>

The tag of the snapshot. Defaults to C<manual>

=item I<name>

New name for $lv. Mutually exclusive with C<date> and C<tag>

=back


=item $lv->resize($size);

Resize the $lv. $size format is I<size>[BKMGTPE]. Default is M.


=item my $path = $lv->get_path();

Return the path of the $lv.


=item my $name = $lv->get_name();

Return the name of $lv.


=item my $vg = $lv->get_vg();

Return the volume group of $lv. $vg is a L<ZHive::Device::Disk::LVM::VG> object.


=item $lv->activate();

Activate $lv.


=item $lv->deactivate();

Deactivate $lv.


=item $lv->delete();

Delete $lv and invalidate the object.


=item my @attrs = $lv->get_attrs();

Returns the list of attributes of $lv. see L<lvs(8)> for more information.


=item my $mapper_path = $lv->get_mapper_path();

Returns the /dev/mapper/<vg>-<lv> path for $lv.


=item my $path = $lv->get_path();

Returns the path of $lv. If the path does not exist (e.g. an inactive
logical volume or thinpool meta volume), returns $lv->get_mapper_path()
instead.


=item my $active = $lv->is_active();

Returns 1 if $lv is active, otherwise returns 0.

=back
