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

package ZHive::Date::Partial;
use parent 'ZHive::Date';

use strict;
use warnings;

use ZHive::Exception;

################################################################################
### ZHive Internal Methods #################################################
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

ZHive::Date::Partial


=head1 SYNOPSIS

    use ZHive::Date::Partial;
    my $date = ZHive::Date::Partial->new('2017-07-31');


=head2 Parent

ZHive::Date


=head2 Methods

=over 4

=item my $date = ZHive::Date->new([ date => C<YYYY[-mm-dd_HH-MM-SS]> ]);

Creates a new date object. if C<date> is not specified, the date of object
instantiation will be used. Note that the date can be partial. Partial
dates cannot have partial fields (i.e. C<YY-mm> is not acceptable since
the year field is not complete).

See L<ZHive::Date> for other valid methods.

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
