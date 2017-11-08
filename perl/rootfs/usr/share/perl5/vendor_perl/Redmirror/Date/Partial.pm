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

package Redmirror::Date::Partial;
use parent 'Redmirror::Date';

use strict;
use warnings;

use Redmirror::Exception;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		date => 'snapshot_date_partial_t'
	};
}

1;
__END__

=head1 NAME

Redmirror::Date::Partial


=head1 SYNOPSIS

    use Redmirror::Date::Partial;
    my $date = Redmirror::Date::Partial->new('2017-07-31');


=head2 Parent

Redmirror::Date


=head2 Methods

=over 4

=item my $date = Redmirror::Date->new([ date => C<YYYY[-mm-dd_HH-MM-SS]> ]);

Creates a new date object. if C<date> is not specified, the date of
object instantiation will be used. Note that the date can be partial. Partial dates cannot have partial fields (i.e. C<YY-mm> is not acceptable since the year field is not complete).

See L<Redmirror::Date> for other valid methods.

=back
