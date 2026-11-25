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

package ZHive::VM::Snapshot;
use parent 'ZHive::VM';

use strict;
use warnings;

no warnings 'redefine';

use ZHive;
use ZHive::Common;
use ZHive::Config;
use ZHive::Exception;
use Errno qw(ENOENT);

use overload
	'cmp' => sub { my ($self, $other, $swap) = @_;
		if (!$swap) {
			return "$self" cmp "$other";
		}
		else {
			return "$other" cmp "$self";
		}
	},
	'""' => sub { my $self = shift; return $self->snapshot_name(); };

################################################################################
### ZHive Internal Methods #################################################
################################################################################

# Don't inheret VM's API methods
sub _class_api_methods
{
	return [
		qw(
		)
	];
}

sub _api_local
{
	my $self = shift;

	return {
			%{ $self->SUPER::_api_local() },
			snapshot_name => 1
		};
}

sub _class_vars_serializable
{
	my $self = shift;

	return {
			%{ $self->SUPER::_class_vars_serializable() },
			tag		=> 'snapshot_tag_t',
			date	=> 'ZHive::Date',
		};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	require XML::Twig;

	my ($class, %args) = @_;

	$args{date} //= ZHive::Date->new();
	$args{tag} //= 'manual';

	if (!defined($args{xml}) && !defined($args{name})) {
		throw("ZHive::VM::Snapshot: Either 'xml' or 'name' is a required attribute");
	}

	my $twig;
	if (defined($args{xml})) {
		# We need to parse the twig to get the name:
		$twig = XML::Twig->new();
		$twig->parse($args{xml});
		$twig = $twig->root();

		delete($args{xml});

		my $name = $twig->first_child_text('name');
		if (defined($args{name}) && $name ne $args{name}) {
			throw("name must match the name in XML or provide one or the other but not both.");
		}

		$args{name} = $name;
	}

	return $class->SUPER::new(%args, twig => $twig);
}

sub from_vm
{
	my ($class, $vm, %args) = @_;

	my $vm_name = $vm->get_name();
	my $skip = delete($args{skip_disk_snapshots});
	my $delay_per_disk = delete($args{delay_per_disk});

	my $self = ZHive::VM::Snapshot->new(%args, name => $vm_name);

	$args{date} //= $self->{date};
	$args{tag} //= $self->{tag};

	my %disk_meta;
	my @created_snaps;
	foreach my $disk ($vm->get_disks()) {
		my $disk_path = $disk->get_path();
		my $ll_dev = $disk->get_ll_dev();

		if (!$disk->supports_snapshot()) {
			warn("$vm_name: Skipping disk " . $disk->get_name() . " ($disk_path): does not support snapshotting");
			next;
		}

		try {
			if (! $skip) {
				my $snap = $disk->snapshot(%args);
				push(@created_snaps, $snap) if defined($snap);
			}
			$disk_meta{$disk_path} = {
				class => ref($disk),
				config => $disk->get_config(),
				hosts => [ $disk->get_hosts() ],
				$ll_dev ? (ll_dev => $ll_dev->get_path()) : ()
			};
		};
		catch {
			foreach my $s (@created_snaps) {
				eval { $s->delete() };
			}
			$vm->throw("$vm_name: Failed to snapshot attached disk " . $disk->get_name(),
				exception => $@);
		};

		# If delay_per_disk is specified, sleep that long after each snapshot
		if ($delay_per_disk) {
			select(undef, undef, undef, $delay_per_disk);
		}
	}

	$self->_save(xml => $vm->libvirt_get_xml(), metadata => \%disk_meta);

	return $self;
}

sub get_snapshot
{
	my ($class, $snapshot_name) = @_;

	my ($date, $tag, $name) = ZHive::Device::Disk::_snapshot_name_parse($snapshot_name);

	return ZHive::VM::Snapshot->new(name => $name, tag => $tag, date => $date);
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});
	my $exclude_newest = delete($filters{exclude_newest});

	my $base_groupdir = ZHive::Config->paths->groups() . 'vm';

	my $dir = _snapshot_path();
	opendir(my $dh, $dir) || throw("Could not open $dir: $!");

	# We only want to match the date for each snapshot since name and tag can
	# be specified multiple times, which we need option_filter to process
	my @snapshot_hashes = ZHive::Device::Disk::_snapshot_name_match_hashref({
			date => $snap_date,
			date_min => $snap_date_min,
			date_max => $snap_date_max
		}, grep { /^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2}_[^_]+_.*$/ } readdir($dh));

	closedir($dh);

	my $h;
	foreach my $filter (keys(%filters)) {
		if ($filter eq 'name') {
			$h->{$filter} = {
				input => [ keys(%{ { map { $_->{$filter} => 1 } @snapshot_hashes } }) ],
				filter => $filters{$filter},
				groupdir => $base_groupdir,
				noun => 'VM::Snapshot',
				case_sensitive => 1,
				%$opts
			};
		}
		else {
			$h->{$filter} = {
				input => [ keys(%{ { map { $_->{$filter} => 1 } @snapshot_hashes } }) ],
				filter => $filters{$filter},
				groupdir => $base_groupdir,
				noun => 'VM::Snapshot',
				%$opts
			};
		}
	}

	# Build Snapshot objects grouped by name in a single pass
	my %snapshots;
	foreach my $snap_h (@snapshot_hashes) {
		push(@{ $snapshots{$snap_h->{name}} },
			ZHive::VM::Snapshot->new(
				date => $snap_h->{date},
				tag  => $snap_h->{tag},
				name => $snap_h->{name}
			));
	}

	# Apply tag+name filters first so exclude_newest operates only on
	# the filtered tag, not across all tags combined; keyed by snapshot
	# name via overloaded stringification
	my %filtered = map { $_ => 1 }
		option_filter($h, map { @{ $snapshots{$_} } } keys(%snapshots));

	my @ret;
	foreach my $snap_name (keys(%snapshots)) {
		my @group = sort(grep { $filtered{$_} } @{ $snapshots{$snap_name} });
		splice(@group, @group >= $exclude_newest ? -$exclude_newest : 0) if $exclude_newest;
		push(@ret, @group);
	}

	if ($get_orphans) {
		my @lvs = ZHive->lv_list(name => ['@all']);
		@ret = ZHive::get_orphans({ vm_snapshot_orphans => 1 }, \@lvs, \@ret);
	}

	return sort(@ret);
}

sub get_snapshots_as_hash
{
	my @snapshots = ZHive::VM::Snapshot->list(name => ['@all']);

	my $h;
	foreach my $s (@snapshots) {
		if (ref($s) ne 'ZHive::VM::Snapshot') {
			throw("get_snapshots_as_hash: Received array with invalid object: " . ref($s));
		}

		my ($date, $tag, $name);
		eval {
			($date, $tag, $name) = ZHive::Device::Disk::_snapshot_name_parse($s->snapshot_name());
		};
		if (! $date) {
			next;
		}

		$h->{$date}->{$tag}->{$name} = $s->get_disk_hosts();
	}

	return $h;
}

sub set_name
{
	my ($self, $name) = @_;

	$self->get_twig()->first_child('name')->set_text($name);
}

sub delete_uuid
{
	my $self = shift;

	$self->get_twig()->first_child('uuid')->delete();
}

sub snapshot_name
{
	my $self = shift;

	return $self->{date}->_date_format() . "_$self->{tag}_$self->{name}";
}

sub snapshot_date
{
	my $self = shift;

	return $self->{date};
}

sub snapshot_tag
{
	my $self = shift;

	return $self->{tag};
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub delete
{
	my $self = shift;

	my $meta = $self->get_metadata();
	my $date = $self->snapshot_date();
	my $tag = $self->snapshot_tag();

	foreach my $disk (keys(%$meta)) {
		my $name = $disk;
		$name =~ s!^.*/!!g;

		my $class = $meta->{$disk}->{class};
		my $disk_snap = $class->list({ quiet => 1 }, snap_date => $date, snap_tag => $tag, snap_name => $name, name => ['@all']);

		if ($disk_snap) {
			$disk_snap->delete();
		}
	}

	my $dir = _snapshot_path() . "/". $self->snapshot_name();
	
	opendir(my $dh, $dir) || throw("Could not open $dir: $!");
	my @files = grep { !/^\.+$/ } readdir($dh);
	closedir($dh);

	foreach my $file (@files) {
		unlink("$dir/$file");
	}

	rmdir($dir);

	return 1;
}

sub get_metadata
{
	require JSON;

	my ($self, %args) = @_;

	my $path = _snapshot_path() . "/" . $self->snapshot_name() . "/metadata.json";

	my $fh;
	if (! open($fh, '<', $path)) {
		return undef if $args{quiet} && $! == ENOENT;
		$self->throw("Unable to open $path: $!");
	}

	local $/;
	my $json = <$fh>;
	close($fh);

	if (! $json) {
		Warn("No JSON found in $path, skipping.");
		return undef;
	}

	return JSON::from_json($json);
}

sub get_disk_hosts
{
	my $self = shift;

	my $hash = $self->get_metadata(quiet => 1);

	return undef if ! defined($hash);

	return { map { $_ => $hash->{$_}->{hosts} } keys(%$hash) };
}

sub get_twig
{
	my $self = shift;

	my $twig = $self->SUPER::get_twig();

	if (! defined($twig)) {
		$self->libvirt_get_xml();
		$twig = $self->SUPER::get_twig();
	}

	return $twig;
}

# This is overloaded because a snapshot does not have libvirt access, but
# it does have an XML which is needed by many functions in the parent class.
sub libvirt_get_xml
{
	my $self = shift;

	return $self->set_xml($self->_read_xml());
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _snapshot_path
{
	my $path = ZHive::Config->paths->snapshots() . 'vm/';

	if (! -d $path) {
		zhive_mkdir($path);
	}

	return $path;
}

sub _save
{
	require JSON;

	my ($self, %data) = @_;

	my $snapshot_path = _snapshot_path();
	if (! -d $snapshot_path) {
		zhive_mkdir($snapshot_path);
	}

	my $dir = "$snapshot_path/" . $self->snapshot_name() . "/";

	zhive_mkdir($dir);

	return zhive_write("$dir/libvirt.xml", $data{xml}) &&
		zhive_write("$dir/metadata.json", JSON::to_json($data{metadata}, { pretty => 1 }));
}

sub _read_xml
{
	my $self = shift;

	my $path = _snapshot_path() . "/" . $self->snapshot_name() . "/libvirt.xml";

	if (open(my $fh, '<', $path)) {
		local $/;
		my $xml = <$fh>;
		close($fh);

		return $xml;
	}
	else {
		$self->throw("Unable to open $path: $!");
	}
}

1;
__END__

=head1 NAME

ZHive::VM::Snapshot - Manage virtual machine snapshot objects


=head1 SYNOPSIS

    use ZHive::VM::Snapshot;

    $vm = ZHive::VM::Snapshot->from_vm($vm_name, %args);


=head2 Parent

L<ZHive::VM>


=head2 Methods

=over 4


=item my $snapshot = ZHive::VM::Snapshot->new(I<%args>);

Create a new snapshot object.

Arguments:

=over 4

=item B<name> I<name>

Name of the VM from which the snapshot was created. Required unless C<xml>
is specified.


=item B<xml> I<xml>

The XML of a VM from which the snapshot was created. Required unless
C<name> is specified.


=item B<date> I<date>

A L<ZHive::Date> object with the date of the snapshot.


=item B<tag> I<tag>

The tag of the snapshot.

=back


=item my $snapshot = ZHive::VM::Snapshot->from_vm(I<$vm>, I<%args>);

Create a snapshot of I<$vm>. The arguments are the same as from C<new>
but C<name> is obtained from I<$vm> so is not required (and in fact
will be overwritten if specified). Note that I<$vm> is a L<ZHive::VM>
object.


=item my $snapshot = ZHive::VM::Snapshot->get_snapshot(I<$snapshot_name>);

Returns a ZHive::VM::Snapshot object given a snapshot name in the
format <date>_<tag>_<name>.


=item my @snapshot_list = ZHive::VM::Snapshot->list(I<%filters>);

Returns an list of L<ZHive::VM::Snapshot> objects.

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> I<@names>

An array of names to filter snapshots against. Note that this is the VM
name, not snapshot name. Supports groups.

=item B<tag> I<@tags>

An array of tags to filter snapshots against.

=item B<orphans> I<0>|I<1>

Returns snapshots that have missing disk snapshots. Defaults to I<0>

=item B<snap_date> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_min> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_max> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<exclude_newest> I<num>

The number of newest snapshots to exclude. Note that this option works
on a per-name basis. In other words, this option will exclude the newest
I<num> snapshots per I<name>. Requires that you specify B<tag>.

=back


=item my $hashref = ZHive>>VM::Snapshot::get_snapshots_as_hash();

Returns a hashref of all snapshots


=item $snapshot->set_name(I<$name>);

Set the name within the XML of $snapshot to I<$name>


=item $snapshot->delete_uuid();

Delete the UUID from the XML of $snapshot.


=item my $snapshot_name = $snapshot->snapshot_name();

Returns the snapshot name in the format <date>_<tag>_<name>.


=item my $snapshot_name = $snapshot->snapshot_date();

Returns the L<ZHive::Date> object of $snapshot.


=item my $snapshot_name = $snapshot->snapshot_tag();

Returns the tag of $snapshot.


=item $snapshot->delete();

Delete the XML file and JSON metadata file from the filesystem. This
will also delete $snapshot since the snapshot object is meaningless
without its XML and JSON.


=item my $meta = $snapshot->get_metadata();

Returns a hashref of the metadata from the metadata.json file in the
snapshot directory.


=item my $disk_hosts = $snapshot->get_disk_hosts();

Returns a hashref of the disks and associated hosts of $snapshot in the
format { disk1_name => \@hosts, ... }


=item my $twig = $snapshot->get_twig();

Returns the twig of $snapshot.


=item my $xml = $snapshot->libvirt_get_xml();

This method is an overload of the ZHive::VM method of the same
name. Since a ZHive::VM::Snapshot object does not have an associated
libvirt object, it acquires its XML from its snapshot XML instead
of libvirt.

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
