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

package ZHive::Lock::DLM::Semaphore;
use parent 'ZHive::Lock::DLM';

use ZHive::Config;
use ZHive::Exception;

use DLM::Client qw/LKM_EXMODE LKF_NOQUEUE/;

use strict;
use warnings;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	return {
		name => 'name_t',
		max_count => 'int_t'
	};
}

sub _class_vars_required
{
	return [ 'name', 'max_count' ];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub down
{
	my $self = shift;

	my $name = $self->{name};

	$self->{_id} //= 0;
	while (1) {
		for (my $i = 1; $i <= $self->{max_count}; $i++) {
			$self->{_lock} = "$self->{name}:$i";
			if ($self->lock(LKM_EXMODE, LKF_NOQUEUE)) {
				return 1;
			}
		}

		select(undef, undef, undef, 0.1);
	}
}

sub up
{
	my $self = shift;

	return $self->unlock();
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (! defined($args{name})) {
		throw("Missing required argument 'name' instantiating $class");
	}

	my $name = $args{name};
	$args{max_count} //= ZHive::Config->semaphores->$name();

	if (! defined($args{max_count})) {
		throw("max_count was not passed and could not determine the setting from ZHive::Config.");
	}

	return $class->SUPER::new(%args);
}

1;
__END__

=head1 NAME

ZHive::Lock::DLM::Semaphore - Manage semaphores for the purpose of
synchronizing processes and exclusive file use. The limits of the
semaphores are defined in L<ZHive::Config>


=head1 SYNOPSIS

    use ZHive::Lock::DLM::Semaphore;

    $s = ZHive::Lock::DLM::Semaphore->new(name => $sem_name, max_count => $N);
    $s->down();
    // do something
    $s->up();


=head2 Parent

L<ZHive::Lock::DLM>


=head2 Methods

=over 4

=item my $s = ZHive::Lock::DLM::Semaphore->new(I<%args>);

Creates a new semaphore object. The semaphore limit is looked up from
L<ZHive::Config>C<< ->semaphores->$name() >> if I<max_count> is not provided.

Arguments:

=over 4

=item B<name> I<$name>

Required. The name of the semaphore, used to look up the concurrency limit
from ZHive::Config if I<max_count> is not specified.

=item B<max_count> I<$n>

Optional. The maximum number of concurrent holders of this semaphore.
Defaults to the value of C<< ZHive::Config->semaphores->$name() >>.

=back


=item $s->down();

Decrement the semaphore by one

=item $s->up();

Increment the semaphore by one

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
