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

package Redmirror::Pacemaker::CIB;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror;
use Redmirror::Pacemaker;
use Redmirror::Common;
use Redmirror::Exception;

use File::Temp qw/tempfile/;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_api_methods
{
	return [
		qw(
			add
			commit
		)
	];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub add
{
	my ($self, @action) = @_;

	if (!$self->{_tmpfile}) {
		$self->_init_tmpfile();
	}

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	my $err;
	popen3([ qw/pcs -f/, $self->{_tmpfile}, @action ], undef, \$err, \$err);
	if (($? >> 8) != 0) {
		$self->throw("Unable to stage action '" . join(' ', @action) . "': $err");
	}

	return 1;
}

sub commit
{
	my $self = shift;

	if (!defined($self->{_tmpfile}) || ! -e $self->{_tmpfile}) {
		$self->throw("You must add an action before committing.");
	}

	# If Pacemaker ever changes its format, you might need to use `pcs cib-push $filename` instead,
	# but currently this is faster:
	my $err;
	popen3([ qw/cibadmin --replace --xml-file/, $self->{_tmpfile} ], undef, \$err, \$err);
	my $ret = ($? >> 8);

	unlink($self->{_tmpfile});
	delete($self->{_tmpfile});

	if ($ret != 0) {
		$self->throw("Failed to commit cib file: $err");
	}

	return 1;
}

sub DESTROY
{
	my $self = shift;

	return unless (defined($self->{_tmpfile}) && -e $self->{_tmpfile});

	unlink($self->{_tmpfile});
	delete($self->{_tmpfile});
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _parse_xml
{
	require XML::LibXML::Simple;

	my $self = shift;

	$self->_init_tmpfile();
	return XML::LibXML::Simple::XMLin(
			$self->{_tmpfile},
			ForceArray => [
				'rsc_location', 'nvpair', 'op', 'primitive'
			]
		);
}

sub _init_tmpfile
{
	my $self = shift;

	if (defined($self->{_tmpfile}) && -e $self->{_tmpfile}) {
		return $self->{_tmpfile};
	}

	# Presently, cibadmin --local --query is equivilent to `pcs cluster cib`, but
	# cibadmin is faster. If this diverges, replace cibadmin with `pcs cluster cib`:
	my ($fh, $filename) = tempfile();
	my $err;
	popen3([ qw/cibadmin --local --query/ ], undef, $fh, \$err);
	close($fh);

	if (($? >> 8) != 0) {
		$self->throw("Unable to query local cib: $err");
	}

	return $self->{_tmpfile} = $filename;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub pcs
{
	my ($self, @action) = @_;

	return $self->add(@action);
}

sub location_info
{
	my $self = shift;

	my $xml = $self->_parse_xml();
	my $rsc_locations = $xml->{configuration}->{constraints}->{rsc_location};

	return Redmirror::Pacemaker::_rsc_location_to_vm_host($rsc_locations);
}

sub resource_attr
{
	my ($self, %opts) = @_;

	my $res = $opts{resource};

	if (!defined($res)) {
		$self->throw("Missing required argument 'resource'.");
	}

	my $xml = $self->_parse_xml();

	my $attrs = $xml->{configuration}->{resources}->{primitive}->{$res};

	return Redmirror::Pacemaker->resource_attr(%opts, _attr_hash => $attrs);
}

1;
__END__

=head1 NAME

Redmirror::Pacemaker::CIB - Stage bulk pcs actions to be commited together


=head1 SYNOPSIS

    use Redmirror::Pacemaker::CIB;

    $cib = Redmirror::Pacemaker::CIB->new();
    $cib->add(qw/resource enable foo/);
    $cib->add(qw/resource enable bar/);
    $cib->commit();


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item $cib->add(@action);

Stage @action to be commited


=item $cib->pcs(@action);

Alias for $cib->add(@action) to make call conventions the same between
classful L<Redmirror::Pacemaker::CIB> and classless L<Redmirror::Pacemaker>


=item $cib->commit();

Commit all actions staged with $cib->add(@action)


=item $h = $cib->location_info();

Returns the hash $h->{vmname}->{nodename}->{ node => nodename, score => 100, id => constraint_id }

The above hash is populated for each location constraint.

Note: Unlike the call of Redmirror::Pacemaker->location_info(), this
call gives the location info from the file that was created. That data
may be stale.


=item my $attr = $cib->resource_attr(I<%args>);

Returns the attribute of a resource given the arguments.

Allowed arguments:

=over 4

=item resource => I<resource>

Name of the resource for which to obtain an attribute.

=item type => I<instance>|I<meta>|I<util>|I<op>

Type of attribute to obtain.

=item key => I<key1>[,I<key2>[,...]]

The name of the attribute or attribute chain to obtain. For example, if
you have an I<op> called C<start> with an attribute called C<timeout>,
then you would do the following: type => 'op', key => 'start,timeout'

=back

=back
