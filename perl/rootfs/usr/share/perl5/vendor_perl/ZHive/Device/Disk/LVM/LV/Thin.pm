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

sub supports_snapshot
{
	return 1;
}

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

	ZHive::Device::Disk::LVM::_lvs_invalidate();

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

# Per-pool result caches: pool_key → { vol_name → bytes }.  Populated on the
# first call per pool via a single bulk pass over all thinmeta files, avoiding
# a redundant LVM query and sort pipeline for each volume in the listing.
my %_pool_usage_cache;
my %_meta_usage_cache;

# WORK IN PROGRESS: results are not reliable; do not use.
sub snapshot_pool_usage
{
	my ($self, %opts) = @_;

	my $pool     = $self->get_pool();
	my $pool_key = $pool->get_name();

	$self->_populate_pool_usage_cache($pool, $pool_key)
		unless exists $_pool_usage_cache{$pool_key};

	return convert_to_unit($_pool_usage_cache{$pool_key}{$self->get_name()} // 0, $opts{unit});
}

# WORK IN PROGRESS: results are not reliable; do not use.
sub snapshot_pool_meta_usage
{
	my ($self, %opts) = @_;

	my $pool     = $self->get_pool();
	my $pool_key = $pool->get_name();

	$self->_populate_meta_usage_cache($pool, $pool_key)
		unless exists $_meta_usage_cache{$pool_key};

	return convert_to_unit($_meta_usage_cache{$pool_key}{$self->get_name()} // 0, $opts{unit});
}

# Scan the thinmeta directory and map each file to the parent thin LV it
# contributes to.  Snapshot files ({regex}_{tag}_{vol}.gz) contribute to vol;
# volume files ({vol}.gz) contribute to themselves.  A single LV->list() call
# is made; list() pre-populates _status on every object so the pool_lv field
# is available via status() without additional lvs invocations.
sub _all_thinmeta_files
{
	my ($self, $pool) = @_;

	my $meta_dir       = ZHive::Config->paths->thinmeta();
	my $thinmeta_regex = ZHive::Config->thinmeta->regex();
	my $pool_name      = $pool->get_name();

	my @all_lvs = ZHive::Device::Disk::LVM::LV->list(name => ['@all']);

	my (%pool_parents, %all_lv_names);
	foreach my $lv (@all_lvs) {
		my $lv_name = $lv->get_name();
		$all_lv_names{$lv_name} = 1;
		my $lv_pool = $lv->status()->{pool_lv} // '';
		$pool_parents{$lv_name} = 1 if $lv_pool eq $pool_name;
	}

	opendir(my $dh, $meta_dir)
		or $self->throw("Failed to open thinmeta directory $meta_dir: $!");
	my @entries = readdir($dh);
	closedir($dh);

	my %vol_files;
	foreach my $file (sort @entries) {
		next unless $file =~ /\.gz$/;

		my $lv_name = $file;
		$lv_name =~ s/\.gz$//;
		next unless exists $all_lv_names{$lv_name};

		# thinmeta_regex contains internal capture groups, so the volume name lands in
		# $+ (last matched group) rather than $1.
		my $parent = ($lv_name =~ /^${thinmeta_regex}_[^_]+_(.+)$/) ? $+ : $lv_name;
		next unless exists $pool_parents{$parent};

		push @{$vol_files{$parent}}, "$meta_dir/$file";
	}

	return %vol_files;
}

# Populate $_pool_usage_cache{$pool_key} for every thin LV in $pool.
# All thinmeta files are read once; data-interval records (vol data_start
# length) are written to a temp file, sorted by (vol, data_start), then piped
# to a merge stage that sums unique allocated bytes per vol.
sub _populate_pool_usage_cache
{
	my ($self, $pool, $pool_key) = @_;

	my $meta_dir = ZHive::Config->paths->thinmeta();

	mkdir("$meta_dir/tmp");

	my %vol_files = $self->_all_thinmeta_files($pool);

	my $tmp = "$meta_dir/tmp/_pool_usage_$$.tmp";
	open(my $tmp_fh, '>', $tmp)
		or $self->throw("Cannot write $tmp: $!");

	foreach my $vol_name (sort keys %vol_files) {
		foreach my $file (@{$vol_files{$vol_name}}) {
			open(my $gz_fh, '-|', 'zcat', $file) or next;
			while (my $line = <$gz_fh>) {
				chomp $line;
				my (undef, $length, $data) = split(/:/, $line);
				print $tmp_fh "$vol_name $data $length\n";
			}
			close($gz_fh);
		}
	}

	close($tmp_fh);

	my ($out, $err);
	popen3([
		[ 'sort', '-T', "$meta_dir/tmp", '-k1,1', '-k2,2n', $tmp ],
		[ 'perl', '-e',
			'my (%tot,$cv,$s,$e);' .
			'while(<STDIN>){chomp;my($v,$ds,$dl)=split;my $de=$ds+$dl;' .
				'if(!defined $cv||$v ne $cv){' .
					'if(defined $cv&&defined $s){$tot{$cv}//=0;$tot{$cv}+=$e-$s}' .
					'$tot{$v}//=0;$cv=$v;$s=$ds;$e=$de}' .
				'elsif($ds<=$e){$e=$de if $de>$e}' .
				'else{$tot{$cv}+=$e-$s;$s=$ds;$e=$de}}' .
			'if(defined $cv&&defined $s){$tot{$cv}+=$e-$s}' .
			'print "$_ $tot{$_}\n" for keys %tot'
		],
	], undef, \$out, \$err);

	unlink($tmp);

	$_pool_usage_cache{$pool_key} = {};
	foreach my $line (split(/\n/, $out)) {
		next unless $line =~ /\S/;
		my ($vol_name, $bytes) = split(/\s+/, $line);
		$_pool_usage_cache{$pool_key}{$vol_name} = $bytes + 0;
	}
}

# Populate $_meta_usage_cache{$pool_key} for every thin LV in $pool.
#
# dm-thin leaf nodes are shared between a thin device and its snapshots via
# copy-on-write.  An entry that appears with the same (origin, length, data)
# triplet in multiple thinmeta files occupies a single physical leaf node;
# counting it per-file overcounts shared nodes.  sort -u on the raw
# "origin:length:data" lines deduplicates shared entries while preserving
# diverged entries where a write caused CoW (same origin, different data
# block → two distinct physical nodes that must each be counted).
#
# After deduplication, classify each entry as a dm-btree range_mapping
# (8-byte key + 16-byte value = 24 bytes) or single_mapping (8-byte key +
# 8-byte value = 16 bytes).  Consecutive single-chunk entries adjacent in
# both origin and data space collapse into one range entry; isolated
# single-chunk entries are counted as single entries.
sub _populate_meta_usage_cache
{
	my ($self, $pool, $pool_key) = @_;

	my $meta_dir  = ZHive::Config->paths->thinmeta();
	my $blocksize = $pool->get_chunk_size();

	my %vol_files = $self->_all_thinmeta_files($pool);

	mkdir("$meta_dir/tmp");

	$_meta_usage_cache{$pool_key} = {};

	foreach my $vol_name (sort keys %vol_files) {
		my @files = @{$vol_files{$vol_name}};

		if (! @files) {
			$_meta_usage_cache{$pool_key}{$vol_name} = 0;
			next;
		}

		my ($out, $err);
		popen3([
			[ 'zcat', @files ],
			# Deduplicate on the full origin:length:data line before any
			# reformatting.  Identical lines are shared physical leaf-node
			# entries and must be counted only once.  Entries that diverged
			# after a CoW write have different data values and sort to
			# different lines, so they are preserved as separate entries.
			[ 'sort', '-T', "$meta_dir/tmp", '-u' ],
			[ 'awk', '-F', ':', '-v', "bs=$blocksize",
				'$2>bs{print "0",$1,$3;next}{print "1",$1,$3}' ],
			[ 'sort', '-T', "$meta_dir/tmp", '-k1,1n', '-k2,2n' ],
			[ 'perl', '-e',
				'my($nr,$ns,$po,$pd,$rl,$bs)=(0,0,undef,undef,0,' . $blocksize . ');' .
				'while(<STDIN>){chomp;my($t,$o,$d)=split;' .
				'if($t==0){$nr++;next}' .
				'if(defined $po&&$o==$po+$bs&&$d==$pd+$bs){$rl++}' .
				'else{if(defined $po){if($rl>=1){$nr++}else{$ns++}}' .
				'$rl=0}' .
				'($po,$pd)=($o,$d)}' .
				'if(defined $po){if($rl>=1){$nr++}else{$ns++}}' .
				'print "$ns $nr\n"'
			],
		], undef, \$out, \$err);

		my ($n_single, $n_range) = split(/\s+/, $out);
		$_meta_usage_cache{$pool_key}{$vol_name} =
			POSIX::ceil(($n_single * 16 + $n_range * 24) / (4096 - 32)) * 4096;
	}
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

=item my $bool = $thin->supports_snapshot();

Returns 1 to indicate that $thin supports snapshotting.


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
Thinmeta entries that appear identically (same origin, length, and data block)
across multiple device files represent shared physical dm-thin B-tree leaf
nodes and are deduplicated before counting.  Entries that diverged after a
copy-on-write write (same origin, different data block) are kept as separate
entries.  Each unique entry is classified as a dm-btree range_mapping (24
bytes: 8-byte key + 16-byte value) or single_mapping (16 bytes: 8-byte key +
8-byte value).  Multi-chunk lines are always range entries.  Single-chunk
lines consecutive in both origin and data space are collapsed into one range
entry; isolated single-chunk lines remain as single entries.  The total byte
cost is divided by the usable capacity of a 4096-byte metadata block (4064
bytes after the 32-byte node header) and rounded up to the nearest block.

Options:

=over 4

=item B<unit> I<unit>

What unit to return the value in. Acceptable units are s, b, k, m, g,
t, e. Defaults to b.

=back

=back

See L<ZHive::Device::Disk::LVM::LV> for more methods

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
