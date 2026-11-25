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

package ZHive::Date;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Exception;

use POSIX;

use constant _DATE_FORMAT => '%Y-%0m-%0d_%0H-%0M-%0S';

use overload
	'eq' => \&_eq,
	'ne' => sub { ! _eq(@_) },
	'lt' => \&_lt,
	'le' => \&_le,
	'gt' => \&_gt,
	'ge' => \&_ge,
	'==' => \&_eq,
	'!=' => sub { ! _eq(@_) },
	'<'  => \&_lt,
	'<=' => \&_le,
	'>'  => \&_gt,
	'>=' => \&_ge,
	'""' => \&_date_format;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	return {
		date	=> 'snapshot_date_t',
		epoch	=> 'int_t'
	};
}

sub _api_local
{
	return { _date_format => 1 };
}

###############################################################################
#### Overloaded Comparator Methods ############################################
###############################################################################

sub _eq
{
	my ($self, $other, $swap) = @_;
	($self, $other) = _swap_and_validate($self, $other, $swap, 'eq');
	return $self->_epoch() == $other->_epoch();
}

sub _lt
{
	my ($self, $other, $swap) = @_;
	($self, $other) = _swap_and_validate($self, $other, $swap, 'lt');
	return $self->_epoch() < $other->_epoch();
}

sub _le
{
	my ($self, $other, $swap) = @_;
	($self, $other) = _swap_and_validate($self, $other, $swap, 'le');
	return $self->_epoch() <= $other->_epoch();
}

sub _gt
{
	my ($self, $other, $swap) = @_;
	($self, $other) = _swap_and_validate($self, $other, $swap, 'gt');
	return $self->_epoch() > $other->_epoch();
}

sub _ge
{
	my ($self, $other, $swap) = @_;
	($self, $other) = _swap_and_validate($self, $other, $swap, 'ge');
	return $self->_epoch() >= $other->_epoch();
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	$args{date} //= strftime(_DATE_FORMAT, localtime($args{epoch} // time()));

	$class->SUPER::new(%args);
}

sub begins_with
{
	my ($self, $other) = @_;

	return $self->{date} =~ /^$other->{date}/;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _swap_and_validate
{
	my ($self, $other, $swap, $op) = @_;

	if ($swap) {
		my $t = $self;
		$self = $other;
		$other = $t;
	}

	if (!ref($self) || !ref($other)) {
		$self->throw("Both operator and operand must be ZHive::Date objects.",
			data => [ $self, $op, $other ]);
	}

	return ($self, $other);
}

sub _epoch
{
	require Time::Local;

	my $self = shift;

	my ($y,$m,$d,$H,$M,$S) = split(/[_-]/, $self->{date});
	$m //= 1; $d //= 1; $H //= 0; $M //= 0; $S //= 0;

	$self->{epoch} //= Time::Local::timelocal($S,$M,$H,$d,$m-1,$y);

	return $self->{epoch};
}

sub _date_format
{
	my $self = shift;
	return strftime(_DATE_FORMAT, localtime($self->_epoch()));
}

1;
__END__

=head1 NAME

ZHive::Date


=head1 SYNOPSIS

    use ZHive::Date;
    my $date = ZHive::Date->new();


=head2 Parent

ZHive::Object


=head2 Methods

=over 4

=item my $date = ZHive::Date->new([ date => C<YYYY-mm-dd_HH-MM-SS> ]);

Creates a new date object. if C<date> is not specified, the date of
object instantiation will be used


=item my $bool = $date->begins_with(I<$date2>);

Compares $date with I<$date2> and returns if $date begins with
I<$date2>. I<$date2> is a L<ZHive::Date::Partial> object. See
L<ZHive::Date::Partial> for more information

=back

=head2 Comparators

All standard comparators are implemented for L<ZHive::Date> and allows
comparison between two L<ZHive::Date> objects. These comparators also
work for L<ZHive::Date::Partial> objects

These are the implemented comparators:

=over 4

=item eq|==

=item ne|!=

=item gt|>

=item ge|>=

=item lt|<

=item le|<=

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
