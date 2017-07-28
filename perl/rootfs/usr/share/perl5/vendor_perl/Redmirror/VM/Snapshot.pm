# Copyright (C) 2014-2017 eWheeler, Inc. <copyright@o.ewheeler.net>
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

use Redmirror::Exception;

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

sub new
{
	require XML::Twig;

	my ($class, %args) = @_;

	if (!defined($args{xml}) && !defined($args{vm_name})) {
		throw("Redmirror::VM::Snapshot: Either 'xml' or 'vm_name' is a required attribute");
	}
	if (! defined($args{tag})) {
		throw("Redmirror::VM::Snapshot: 'tag' is a required attribute");
	}
	if (! defined($args{date})) {
		throw("Redmirror::VM::Snapshot: 'date' is a required attribute");
	}

	my $twig;
	if (defined($args{xml})) {
		# We need to parse the twig to get the name:
		$twig = XML::Twig->new();
		$twig->parse($args{xml});
		$twig = $twig->root();

		delete($args{xml});
		$args{vm_name} = $twig->first_child_text('name');
	}

	return $class->SUPER::new(%args, twig => $twig);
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

sub delete_xml
{
	my $self = shift;

	my ($path) = Redmirror::VM::get_snapshot_paths($self->{vm_name}, $self->{date}, $self->{tag});
	unlink($path);
	unlink("$path.json");
}

sub snapshot_name
{
	my $self = shift;

	return "$self->{date}_$self->{tag}_$self->{vm_name}";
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

sub get_disk_hosts
{
	require JSON;

	my $self = shift;

	my ($path) = Redmirror::VM::get_snapshot_paths($self->{vm_name}, $self->{date}, $self->{tag});
	$path = "$path.json";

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

sub get_snapshot
{
	my ($class, $snapshot_name) = @_;

	my ($date, $tag, $name) = Redmirror::Device::Disk::_snapshot_name_parse($snapshot_name);

	my $xml = Redmirror::VM::get_snapshot_xml($name, $date, $tag);

	return Redmirror::VM::Snapshot->new(xml => $xml, tag => $tag, date => $date);
}

# This is overloaded because a snapshot does not have libvirt access, but
# it does have an XML which is needed by many functions in the parent class.
sub libvirt_get_xml
{
	my $self = shift;

	return Redmirror::VM::get_snapshot_xml($self->{vm_name}, $self->{date}, $self->{tag});
}

1;
__END__
