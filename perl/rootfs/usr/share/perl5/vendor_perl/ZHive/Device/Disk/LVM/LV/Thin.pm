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

package ZHive::Device::Disk::LVM::LV::Thin;
use parent 'ZHive::Device::Disk::LVM::LV';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common;
use ZHive::Lock;
use ZHive::Device::Disk;

use POSIX;
use File::Basename;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_required
{
	return [ qw/name/ ];
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub snapshot
{
	require ZHive::Device::Disk::LVM::LV::Thin::Snapshot;

	my ($self, %args) = @_;

	my $activate = (defined($args{name}) || $args{clone});

	my $class = 'ZHive::Device::Disk::LVM::LV::Thin::Snapshot';
	if ($activate) {
		$class = 'ZHive::Device::Disk::LVM::LV::Thin';
	}

	my %default_flags = (
		# $self->getname() is last in the argument list since this is the default name.
		# Don't let it get overwritten.
		name				=> ZHive::Device::Disk::_snapshot_name(%args, name => $self->{name}),
		# Activating large numbers of snapshots on boot time is slow, so only auto activate if
		# name or clone are specified.
		setactivationskip	=> $activate ? 'n' : 'y',
		autobackup			=> 'n',
	);

	# Remove these since they are not options that can be passed to lvcreate
	delete($args{date});
	delete($args{tag});
	delete($args{clone});

	my %flags = %default_flags;
	foreach my $key (keys %args) {
		$flags{$key} = $args{$key} if exists($args{$key});
	}

	$self->throw("Argument 'name' must be defined.") if not defined($flags{name});

	my @flags = map {
			if (defined($flags{$_})) {
				( "--$_", $flags{$_} )
			}
			else {
				( "--$_" )
			}
		} keys %flags;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_lvm.lock');

	my $txt;

	$lock->lock();
	popen3([ 'lvcreate', @flags, '--snapshot', $self->{vg}->get_name() . '/' . $self->{name} ],
		undef,
		\$txt,
		\$txt);
	$lock->unlock();

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return $class->new(name => $flags{name}, vg => $self->{vg});
}

sub revert
{
	my ($self, %opts) = @_;

	my $backup_date = delete($opts{backup_date}) // ZHive::Date->new();
	my $backup_tag = delete($opts{backup_tag}) // 'reverted';

	if ($opts{snap_date} && ! ref($opts{snap_date})) {
		$opts{snap_date} = ZHive::Date->new(date => $opts{snap_date});
	}

	my $snapshot = $self->get_snapshots(%opts);
	if (! $snapshot) {
		$self->throw("Could not find a snapshot from the provided options.", data => \%opts);
	}

	my $name = $self->get_name();
	$self->rename(date => $backup_date, tag => $backup_tag);
	$self->deactivate();

	my $lv = $snapshot->snapshot(setactivationskip => 'n', name => $name);
	$lv->activate();

	return $lv;
}

sub get_pool
{
	my $self = shift;

	my $status = $self->status();

	return ZHive::Device::Disk::LVM::LV::Thinpool->new(vg => $status->{vg_name}, name => $status->{pool_lv});
}

sub get_dev_id
{
	my ($self, $vgbackup) = @_;

	my $vg = $self->get_vg();
	my $vg_name = $vg->get_name();
	$vgbackup //= $vg->get_vgbackup_hash();

	my $vols = $vgbackup->{$vg_name}->{logical_volumes};
	foreach my $vol (keys(%$vols)) {
		if ($vol eq $self->get_name()) {
			return $self->{dev_id} = $vols->{$vol}->{segment1}->{device_id};
		}
	}

	$self->throw("Failed to find device ID");
}

sub get_snapshots
{
	my ($self, %opts) = @_;

	return ZHive::Device::Disk::LVM::LV->list(%opts, snap_name => $self->get_name());
}

sub _thinmeta_files
{
	my ($self) = @_;

	my $vol_name = $self->get_name();
	my $meta_dir = ZHive::Config->paths->thinmeta();

	my @volumes = ZHive::Device::Disk::LVM::LV->list(name => ['@all'], snap_name => $vol_name);
	my %names = map { $_->get_name() => 1 } @volumes;
	$names{$vol_name} = 1;

	opendir(my $dh, $meta_dir)
		or $self->throw("Failed to open thinmeta directory $meta_dir: $!");

	my $thinmeta_regex = ZHive::Config->thinmeta->regex();
	my @files = grep { /${thinmeta_regex}_[^_]+_$vol_name\.gz$/ || /^${vol_name}\.gz$/ } readdir($dh);
	close($dh);

	my @existing_files;
	foreach my $file (sort @files) {
		my $name = $file;
		$name =~ s/\.gz$//;
		if ($names{$name}) {
			push(@existing_files, "$meta_dir/$file");
		}
	}

	return @existing_files;
}

sub snapshot_pool_usage
{
	my ($self, %opts) = @_;

	my $meta_dir = ZHive::Config->paths->thinmeta();
	my $pool = $self->get_pool();
	my $blocksize = $pool->get_chunk_size();

	my @existing_files = $self->_thinmeta_files();

	mkdir("$meta_dir/tmp");

	# Sort data-pool intervals by start offset, then merge overlapping ranges
	# to count unique allocated bytes in O(n log n).
	my ($out, $err);
	popen3([
		[ 'zcat', @existing_files ],
		[ 'awk', '-F', ':', '{print $3 " " $2}' ],
		[ 'sort', '-T', "$meta_dir/tmp", '-k1,1n' ],
		[ 'perl', '-e',
			'my ($tot,$s,$e)=(0,undef,undef);' .
			'while(<STDIN>){my($ds,$dl)=split;my $de=$ds+$dl;' .
			'if(!defined $s){($s,$e)=($ds,$de)}' .
			'elsif($ds<=$e){$e=$de if $de>$e}' .
			'else{$tot+=$e-$s;($s,$e)=($ds,$de)}}' .
			'$tot+=$e-$s if defined $s;print "$tot\n"'
		],
	], undef, \$out, \$err);

	return convert_to_unit($out + 0, $opts{unit});
}

sub snapshot_pool_meta_usage
{
	my ($self, %opts) = @_;

	my $meta_dir = ZHive::Config->paths->thinmeta();
	my $pool = $self->get_pool();
	my $blocksize = $pool->get_chunk_size();

	my @existing_files = $self->_thinmeta_files();

	mkdir("$meta_dir/tmp");

	# Classify each line as a dm-btree range_mapping (8-byte key + 16-byte
	# value = 24 bytes) or single_mapping (8-byte key + 8-byte value = 16
	# bytes).  Multi-chunk lines are always range entries.  Single-chunk lines
	# that are consecutive in both origin and data space collapse into one range
	# entry; isolated single-chunk lines are counted as single entries.
	#
	# awk prefixes each line with "0" (multi-chunk) or "1" (single-chunk) and
	# emits origin and data fields; sort orders by type then origin so all
	# range entries arrive before singles and singles arrive sorted for run
	# detection.  The inline perl streams through without slurping all
	# decompressed thinmeta into memory.
	my ($out, $err);
	popen3([
		[ 'zcat', @existing_files ],
		[ 'awk', '-F', ':', '-v', "bs=$blocksize",
			'$2 > bs {print "0", $1, $3; next} {print "1", $1, $3}' ],
		[ 'sort', '-T', "$meta_dir/tmp", '-k1,1n', '-k2,2n' ],
		[ 'perl', '-e',
			'my ($nr,$ns,$po,$pd,$rl,$bs)=(0,0,undef,undef,0,' . $blocksize . ');' .
			'while(<STDIN>){chomp;my($t,$o,$d)=split;' .
			'if($t==0){$nr++;next}' .
			'if(defined $po&&$o==$po+$bs&&$d==$pd+$bs){$rl++}' .
			'else{if(defined $po){if($rl>=1){$nr++}else{$ns++}}' .
			'$rl=0;($po,$pd)=($o,$d)}' .
			'}' .
			'if(defined $po){if($rl>=1){$nr++}else{$ns++}}' .
			'print "$ns $nr\n"'
		],
	], undef, \$out, \$err);

	my ($n_single, $n_range) = split(/\s+/, $out);
	my $metadata_bytes = POSIX::ceil(($n_single * 16 + $n_range * 24) / (4096 - 32)) * 4096;

	return convert_to_unit($metadata_bytes, $opts{unit});
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::LVM::LV::Thin - Manage LVM Thin volumes


=head1 SYNOPSIS

    use ZHive::Device::Disk::LVM::LV::Thin;

    $lv = ZHive::Device::Disk::LVM::LV::Thin->new(name => $name, vg => $vg);


=head2 Parent

L<ZHive::Device::Disk::LVM::LV>


=head2 Methods

=over 4

=item my $snap = $thin->snapshot(%args);

Create a snapshot of $thin

Arguments:

=over 4

=item B<date> I<date>

Override the date with a L<ZHive::Date> object

=item B<tag> I<tag>

The tag of the snapshot. Defaults to C<manual>

=item B<name> I<name>

The name to give the snapshot. This option is mutually exclusive with date and name

=item B<setactivationskip> I<y>|I<n>

Flag LVM to skip activation of the snapshot. Defaults to C<n>

=back

See L<lvcreate(8)> for more options


=item my $lv = $thin->revert(%opts);

Revert $thin to a previous snapshot

Options:

=over 4

=item B<snap_date> I<date>

The date of the snapshot from which to revert.

=item B<snap_tag> I<tag>

The tag of the snapshot from which to revert.

=item B<backup_date> I<date>

The date of the backup snapshot to create. Default is the current date
and time.

=item B<backup_tag> I<tag>

The tag of the backup snapshot to create. Default is 'reverted'.

=back


=item my $pool = $thin->get_pool();

Returns the pool object of $thin.


=item my $dev_id = $thin->get_dev_id($vgbackup);

Returns DM device ID from vgcfgbackup for $thin. You can optionally
pass it $vgbackup if you already have a vgbackup_hash. See
get_vgbackup_hash() in L<ZHive::Device::Disk::LVM::VG> for more
information


=item my @snapshots = $thin->get_snapshots(%filters);

Returns a list of all snapshots for $thin. %filters are the same as
L<ZHive::Device::Disk::LVM::LV>->list()


=item my $size = $thin->snapshot_pool_usage(%opts);

Returns the total data pool usage for $thin including all snapshots.
Unique pool blocks are counted by deduplicating across all volume and
snapshot thinmeta mappings.

Options:

=over 4

=item B<unit> I<unit>

What unit to return the value in. Acceptable units are s, b, k, m, g,
t, e. Defaults to b.

=back


=item my $size = $thin->snapshot_pool_meta_usage(%opts);

Returns the estimated metadata LV usage for $thin including all snapshots.
Each thinmeta line is classified as a dm-btree range_mapping (24 bytes: 8-byte
key + 16-byte value) or single_mapping (16 bytes: 8-byte key + 8-byte value).
Multi-chunk lines are always range entries.  Single-chunk lines that are
consecutive in both origin and data space are collapsed into one range entry;
isolated single-chunk lines remain as single entries.  The total byte cost is
divided by the usable capacity of a 4096-byte metadata block (4064 bytes after
the 32-byte node header) and rounded up to the nearest block.

Options:

=over 4

=item B<unit> I<unit>

What unit to return the value in. Acceptable units are s, b, k, m, g,
t, e. Defaults to b.

=back

=back

See L<ZHive::Device::Disk::LVM::LV> for more methods
