# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

package Redmirror::VM::Snapshot;
use parent 'Redmirror::VM';

use strict;
use warnings;

use Redmirror::Config;
use Redmirror::Exception;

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
### Redmirror Internal Methods #################################################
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
			date	=> 'Redmirror::Date',
		};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	require XML::Twig;

	my ($class, %args) = @_;

	$args{date} //= Redmirror::Date->new();
	$args{tag} //= 'manual';

	if (!defined($args{xml}) && !defined($args{vm_name})) {
		throw("Redmirror::VM::Snapshot: Either 'xml' or 'vm_name' is a required attribute");
	}

	my $twig;
	if (defined($args{xml})) {
		# We need to parse the twig to get the name:
		$twig = XML::Twig->new();
		$twig->parse($args{xml});
		$twig = $twig->root();

		delete($args{xml});

		my $name = $twig->first_child_text('name');
		if (defined($args{vm_name}) && $name ne $args{vm_name}) {
			throw("vm_name must match the name in XML or provide one or the other but not both.");
		}

		$args{vm_name} = $name;
	}

	return $class->SUPER::new(%args, twig => $twig);
}

sub from_vm
{
	my ($class, $vm, %args) = @_;

	my $vm_name = $vm->get_name();
	my $skip = delete($args{skip_disk_snapshots});
	my $delay_per_disk = delete($args{delay_per_disk});

	my $self = Redmirror::VM::Snapshot->new(%args, vm_name => $vm_name);

	$args{date} //= $self->{date};
	$args{tag} //= $self->{tag};

	my %disk_hosts;
	foreach my $disk ($vm->get_disks()) {
		try {
			if (! $skip) {
				$disk->snapshot(%args);
			}
			$disk_hosts{$disk->get_name()} = [ $disk->get_hosts() ];
		};
		catch {
			$vm->throw("$vm_name: Failed to snapshot attached disk " . $disk->get_name());
		};

		# If delay_per_disk is specified, sleep that long after each snapshot
		if ($delay_per_disk) {
			select(undef, undef, undef, $delay_per_disk);
		}
	}

	$self->_save(xml => $vm->libvirt_get_xml(), metadata => { disk_hosts => \%disk_hosts });

	return $self;
}

sub get_snapshot
{
	my ($class, $snapshot_name) = @_;

	my ($date, $tag, $name) = Redmirror::Device::Disk::_snapshot_name_parse($snapshot_name);

	return Redmirror::VM::Snapshot->new(vm_name => $name, tag => $tag, date => $date);
}

sub list
{
	my ($class, %args) = @_;

	if ($args{exclude_newest} && !$args{tag}) {
		throw("tag is required when using exclude_newest");
	}

	my $dir = Redmirror::Config->paths->snapshots();
	opendir(my $dh, $dir) || throw("Could not open $dir: $!");

	my @snapshots = map { [ Redmirror::Device::Disk::_snapshot_name_parse($_) ] }
		grep { /^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2}_[a-zA-Z0-9-]+_[a-zA-Z][a-zA-Z0-9.-]*$/ } readdir($dh);
	closedir($dh);

	my %snapshots;
	foreach my $snapshot (@snapshots) {
		my ($date, $tag, $name) = @$snapshot;
		my $matched = 1;

		$matched = 0 if (defined($args{date}) && !$date->begins_with($args{date}));
		$matched = 0 if (defined($args{tag}) && $args{tag} ne $tag);
		$matched = 0 if (defined($args{name}) && $args{name} ne $name);
		$matched = 0 if (defined($args{date_min}) && $date le $args{date_min});
		$matched = 0 if (defined($args{date_max}) && $date ge $args{date_max});

		push(@{ $snapshots{$name} },
			Redmirror::VM::Snapshot->new(date => $date, tag => $tag, vm_name => $name)) if $matched;
	}

	my @ret;
	foreach my $snap_name (keys %snapshots) {
		my $exclude_newest = $args{exclude_newest};
		@{ $snapshots{$snap_name} } = sort(@{ $snapshots{$snap_name} });
		while (defined($exclude_newest) && $exclude_newest--) {
			pop(@{ $snapshots{$snap_name} });
		}
		push(@ret, @{ $snapshots{$snap_name} });
	}

	return sort(@ret);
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

	return $self->{date}->_date_format() . "_$self->{tag}_$self->{vm_name}";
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

	my $dir = Redmirror::Config->paths->snapshots() . "/". $self->snapshot_name();
	
	opendir(my $dh, $dir) || throw("Could not open $dir: $!");
	my @files = grep { !/^\.+$/ } readdir($dh);
	closedir($dh);

	foreach my $file (@files) {
		unlink("$dir/$file");
	}

	rmdir($dir);

	# Do our best to invalidate this object since it was deleted:
	delete($self->{$_}) foreach keys %$self;
	bless($self, 'VM::SNAPSHOT_DELETED_OBJECT');

	return 1;
}

sub get_disk_hosts
{
	require JSON;

	my $self = shift;

	my $path = Redmirror::Config->paths->snapshots() . "/" . $self->snapshot_name() . "/metadata.json";

	if (open(my $fh, '<', $path)) {
		local $/;
		my $json = <$fh>;
		close($fh);

		my $hash = JSON::from_json($json);
		return $hash->{disk_hosts};
	}
	else {
		$self->throw("Unable to open $path: $!");
	}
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

sub _save
{
	require JSON;

	my ($self, %data) = @_;

	my $dir = Redmirror::Config->paths->snapshots() . "/" . $self->snapshot_name() . "/";

	my $prev_umask = umask(Redmirror::Config->perms->snapshot_umask());

	mkdir($dir);

	umask($prev_umask);

	_chown(Redmirror::Config->perms->snapshot_user(),
		Redmirror::Config->perms->snapshot_group(),
		$dir);

	return $self->_save_file("$dir/libvirt.xml", $data{xml}) &&
		$self->_save_file("$dir/metadata.json", JSON::to_json($data{metadata}));
}

sub _save_file
{
	my ($self, $file, $data) = @_;

	my $prev_umask = umask(Redmirror::Config->perms->snapshot_umask());

	open(my $out, '>', $file) ||
		$self->throw("Cannot save VM XML to $file: $!");

	print $out $data;

	_chown(Redmirror::Config->perms->snapshot_user(),
		Redmirror::Config->perms->snapshot_group(),
		$file);

	close($out);

	umask($prev_umask);

	return 1;
}

sub _chown
{
	my ($user, $group, @files) = @_;

	my $uid = getpwnam($user);
	if (!defined($uid)) {
		throw("Cannot find user: " . $user);
	}
	my $gid = getgrnam($group);
	if (!defined($gid)) {
		throw("Cannot find group: " . $group);
	}

	my $ret = chown($uid, $gid, @files);
	if ($ret != @files) {
		throw("Unable to change ownership of " . @files - $ret . " files, possibly $files[0]: $!", data => \@files);
	}

	return $ret;
}

sub _read_xml
{
	my $self = shift;

	my $path = Redmirror::Config->paths->snapshots() . "/" . $self->snapshot_name() . "/libvirt.xml";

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

Redmirror::VM::Snapshot - Manage virtual machine snapshot objects


=head1 SYNOPSIS

    use Redmirror::VM::Snapshot;

    $vm = Redmirror::VM::Snapshot->from_vm($vm_name, %args);


=head2 Parent

L<Redmirror::VM>


=head2 Methods

=over 4


=item my $snapshot = Redmirror::VM::Snapshot->new(I<%args>);

Create a new snapshot object.

Allowed arguments are:

=over 4

=item vm_name => I<name>

Name of the VM from which the snapshot was created. Required unless C<xml>
is specified.


=item xml => I<xml>

The XML of a VM from which the snapshot was crated. Required unless
C<vm_name> is specified.


=item date => I<date>

A L<Redmirror::Date> object with the date of the snapshot.


=item tag => I<tag>

The tag of the snapshot.

=back


=item my $snapshot = Redmirror::VM::Snapshot->from_vm(I<$vm>, I<%args>);

Create a snapshot of I<$vm>. The arguments are the same as from C<new>
but C<vm_name> is obtained from I<$vm> so is not required (and in fact
will be overwritten if specified). Note that I<$vm> is a L<Redmirror::VM>
object.


=item my $snapshot = Redmirror::VM::Snapshot->get_snapshot(I<$snapshot_name>);

Returns a Redmirror::VM::Snapshot object given a snapshot name in the
format <date>_<tag>_<vm_name>.


=item my @snapshot_list = Redmirror::VM::Snapshot->list(I<%args>);

Returns an list of L<Redmirror::VM::Snapshot> objects filtered by the arguments in I<%args>.

Allowed arguments are:

=over 4

=item date => I<date>

A specific date to filter snapshots with. I<date> is a L<Redmirror::Date>
object.

=item date_min => I<date>

A minimum date to filter snapshots with. I<date> is a
L<Redmirror::Date::Partial> object.

=item date_max => I<date>

A maximum date to filter snapshots with. I<date> is a
L<Redmirror::Date::Partial> object.

=item tag => I<tag>

The tag to filter snapshots with.

=item name => I<name>

The name to filter snapshots with. Note that this is the VM name, not
snapshot name.

=item exclude_newest => I<num>

The number of newest snapshots to exclude. Note that this option works
on a per-name basis. In other words, this option will exclude the newest
I<num> snapshots per I<name>. Requires that you specify I<tag>.

=back


=item $snapshot->set_name(I<$name>);

Set the name within the XML of $snapshot to I<$name>


=item $snapshot->delete_uuid();

Delete the UUID from the XML of $snapshot.


=item $snapshot->delete();

Delete the XML file and JSON metadata file from the filesystem. This
will also delete $snapshot since the snapshot object is meaningless
without its XML and JSON.


=item my $snapshot_name = $snapshot->snapshot_name();

Returns the snapshot name in the format <date>_<tag>_<name>.


=item my $snapshot_name = $snapshot->snapshot_date();

Returns the L<Redmirror::Date> object of $snapshot.


=item my $snapshot_name = $snapshot->snapshot_tag();

Returns the tag of $snapshot.


=item my $disk_hosts = $snapshot->get_disk_hosts();

Returns a hashref of the disks and associated hosts of $snapshot in the format { disk1_name => \@hosts, ... }


=item my $twig = $snapshot->get_twig();

Returns the twig of $snapshot.


=item my $xml = $snapshot->libvirt_get_xml();

This method is an overload of the Redmirror::VM method of the same
name. Since a Redmirror::VM::Snapshot object does not have an associated
libvirt object, it acquires its XML from its snapshot XML instead
of libvirt.

=back
