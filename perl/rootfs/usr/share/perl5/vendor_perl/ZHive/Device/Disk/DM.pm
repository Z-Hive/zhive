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

package ZHive::Device::Disk::DM;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Common qw/popen popen3/;
use ZHive::Exception;

################################################################################
### Class Methods ##############################################################
################################################################################

sub detect_class
{
	my ($class, %args) = @_;

	my @table;
	try {
		@table = dm_table($args{path});
	};

	return undef if ! @table;

	my $type = $table[0]->[2];
	return 'ZHive::Device::Disk::DM::Thin' if ($type eq 'thin');
	return 'ZHive::Device::Disk::DM::Thinpool' if ($type eq 'thin-pool');

	$class->throw("DM $type not yet supported.");
}

sub deactivate
{
	my $self = shift;

	if (! $self->is_active()) {
		return 1;
	}

	return $self->dm_remove();
}

sub rename
{
	my ($self, $new_name) = @_;

	if ($self->is_active()) {
		_dmsetup('rename', $self->get_dm_name(), $new_name);
	}

	$self->{name} = $new_name;
	$self->{path} = "/dev/mapper/$new_name";

	return 1;
}

sub get_dm_name
{
	my $self = shift;

	return $self->get_name();
}

sub get_path
{
	my $self = shift;

	return $self->{path} //= '/dev/mapper/' . $self->get_dm_name();
}

sub get_mapper_path
{
	my $self = shift;

	return $self->get_path();
}

sub get_options
{
	my $self = shift;

	my $index = $self->get_option_index();

	my @table = $self->dm_table();
	while ($index != 0) {
		shift(@table);
	}

	# Shift off the number of options
	shift(@table);

	return @table;
}

sub get_mapper_name
{
	my @args = @_;

	# if $args[0] does not start with ZHive::Device::Disk::DM, we
	# are not a DM object, so whatever object it is needs to have
	# implemented its own get_mapper_name.
	if (index(ref($args[0]), __PACKAGE__) == 0) {
		my $self = shift(@args);
		return $self->get_name();
	}
	elsif (ref($args[0])) {
		throw(ref($args[0]) . " is not a DM object", data => \@args);
	}

	my ($major, $minor) = @args;

	my $mapper_name = popen(qw!dmsetup info --noheading -c -o name!,
		"-j", $major, "-m", $minor);
	my $ret = ($? >> 8);
	chomp($mapper_name);

	if ($ret != 0) {
		throw("Could not determine a path for major:minor $major:$minor: $mapper_name\n");
	}

	return $mapper_name;
}

sub dm_create
{
	my ($name, @table) = @_;

	my @processed_table;
	my $i = 0;
	foreach my $line (@table) {
		foreach my $word (@{ $line }) {
			if (ref($word) eq 'ARRAY') {
				push(@{ $processed_table[$i] }, scalar(@$word), @$word);
			}
			else {
				push(@{ $processed_table[$i] }, $word);
			}
		}
		$i++;
	}

	my $table = join("\n", map { join(' ', @$_) } @processed_table) . "\n";

	my ($out, $err);
	popen3([ qw(dmsetup create), $name ], $table, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("Failed to call `dmsetup create $name` with table:\n$table\n $out $err");
	}

	return ZHive::Device::Disk::DM->new(path => "/dev/mapper/$name");
}

sub dm_reload
{
	my ($self, $offset, $length, $table) = @_;

	if (! $self->is_active()) {
		$self->throw("Cannot reload an inactive table. Perhaps you meant to call dm_create?");
	}

	my $info = $self->dm_info();

	my $is_suspended = ($info->{State} eq 'SUSPENDED');

	if (! $is_suspended) {
		$self->dm_suspend();
	}

	try {
		_dmsetup('reload', $self->get_path(), '--table', "$offset $length $table");
	};

	if (! $is_suspended) {
		$self->dm_resume();
	}

	catch {
		$self->throw("Failed to reload table for $self->{name}: " . $@->message());
	};
}

sub dm_message
{
	my ($self, $sector, $message) = @_;

	if (! $self->is_active()) {
		$self->throw("$self->{path} is inactive, cannot send message '$message'");
	}

	return _dmsetup('message', $self->get_path(), $sector, $message);
}

sub dm_remove
{
	my $self = shift;

	return _dmsetup('remove', $self->get_path());
}

sub dm_resume
{
	my $self = shift;

	return _dmsetup('resume', $self->get_path());
}

sub dm_suspend
{
	my $self = shift;

	return _dmsetup('suspend', $self->get_path());
}

sub dm_status
{
	my $self = shift;

	return _dmsetup('status', $self->get_path());
}

sub dm_table
{
	my $self = shift;

	my $table_arg;
	if (ref($self)) {
		$table_arg = $self->get_mapper_name();
		if (! $self->is_active()) {
			$self->throw("Cannot get table of inactive DM target " . $self->get_name());
		}
	}
	else {
		$table_arg = $self;
	}

	my $table = _dmsetup('table', $table_arg);
	chomp($table);

	my @ret = split(/\n/, $table);
	return map { [ split(/\s+/, $_) ] } @ret;
}

sub dm_info
{
	my $self = shift;

	my $raw_info = _dmsetup('info', $self->get_path());

	my $info;
	foreach my $line (split("\n", $raw_info)) {
		if ($line =~ m!^([^:]+):\s*(.+)$!) {
			$info->{$1} = $2;
		}
	}

	return $info;
}

sub _build_options
{
	my @options = @_;

	if (! @options) {
		return undef;
	}

	return join(' ', scalar(@options), @options);
}

sub _dmsetup
{
	my @args = @_;

	my ($out, $err);
	popen3([ 'dmsetup', @args ], undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		throw("ZHive::Device::Disk::DM::_dmsetup: Failed to call `dmsetup "
			. join(' ', @args) . "`: $out $err");
	}

	if (defined($out)) {
		return $out;
	}

	return 1;
}


1;
__END__

=head1 NAME

ZHive::Device::Disk::DM - Manage device mapper objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk;

    $disk = ZHive::Device::Disk->detect($path);
    @table = $disk->dm_table();


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item my $class = ZHive::Device::Disk::DM->detect_class(I<%args>);

Returns the class given I<%args>.

Arguments:

=over 4

=item B<path> I<path>

Path of the device.

=back


=item $disk->deactivate();

Deactive $disk (dmsetup remove).


=item $disk->rename(I<$new_name>);

Rename $disk to I<$new_name>


=item my $dm_name = $disk->get_dm_name();

Returns the device mapper name of $disk


=item my $name = $disk->get_mapper_name();

Same as $disk->get_name();


=item my $name = ZHive::Device::Disk::DM::get_mapper_name(I<$major>, I<$minor>);

Returns the mapper name of the device with the provide I<$major>
and I<$minor>


=item my $path = $disk->get_path();

Returns the path of $disk


=item my $mapper_path = $disk->get_mapper_path();

Same as get_path()


=item my @options = $disk->get_options();

Returns the DM options for $disk


=item ZHive::Device::Disk::DM::dm_create(I<$name>, I<@table>);

Creates a ZHive::Device::Disk::DM given the provided I<@table>. See
L<dmsetup> for table format and options.


=item $disk->dm_reload(I<$offset>, I<$length>, I<$table>);

Reload the table for $disk with the provided options. See L<dmsetup>
for reload options.


=item $disk->dm_message(I<$sector>, I<$message>);

Send I<$message> to $disk. If I<$sector> is not needed, pass 0.


=item $disk->dm_remove();

Remove (deactivate) $disk


=item $disk->dm_resume();

Resume $disk if it is suspended


=item $disk->dm_suspend();

Suspend $disk


=item my $status = $disk->dm_status();

Return the status table of $disk


=item my @table = $disk->dm_table();

Returns the dmsetup table of $disk. Each element of @table is an arrayref
of a line of the table split on each word in the line.


=item my $info = $disk->dm_info();

Returns a hashref of the status of $disk

=back

See L<ZHive::Device::Disk> for more available methods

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
