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

sub _class_vars_serializable
{
my $self = shift;

return {
		%{ $self->SUPER::_class_vars_serializable() },
		tag		=> 'snapshot_tag_t',
		date	=> 'snapshot_date_t',
	};
}

sub new
{
	my ($class, %args) = @_;

	if (! defined($args{xml})) {
		throw("Redmirror::VM::Snapsot: 'xml' is a required attribute");
	}
	if (! defined($args{tag})) {
		throw("Redmirror::VM::Snapsot: 'tag' is a required attribute");
	}
	if (! defined($args{date})) {
		throw("Redmirror::VM::Snapsot: 'date' is a required attribute");
	}

	# We need to parse the twig to get the name:
	my $twig = XML::Twig->new();
	$twig->parse($args{xml});
	$twig = $twig->root();

	delete($args{xml});
	$args{vm_name} = $twig->first_child_text('name');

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

sub snapshot_name
{
	my $self = shift;

	return "$self->{date}_$self->{tag}_$self->{vm_name}";
}

sub get_snapshot
{
	my ($class, $snapshot_name) = @_;

	my ($date, $tag, $name) = split('_', $snapshot_name);

	my $xml = Redmirror::VM::get_snapshot_xml($name, $date, $tag);

	return Redmirror::VM::Snapshot->new(xml => $xml, tag => $tag, date => $date);
}

1;
__END__
