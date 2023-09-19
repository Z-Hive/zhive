# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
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
	return { name => 'name_t' };
}

sub _class_vars_required
{
	return [ 'name' ];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub down
{
	my $self = shift;

	my $name = $self->{name};
	my $N = ZHive::Config->semaphores->$name();

	if (! $N) {
		$self->throw("Could not get limit for the semaphore $self->{name}");
	}

	$self->{_id} //= 0;
	while (1) {
		my $lock;
		for (my $i = 1; $i <= $N; $i++) {
			$lock = "$self->{name}:$i";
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
	if (! ZHive::Config->semaphores->$name()) {
		throw("You must configure a semaphore limit in zhive.conf before you can instantiate a semaphore object for $args{name}");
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

    $s = ZHive::Lock::DLM::Semaphore->new(name => $sem_name);
    $s->down();
    // do something
    $s->up();


=head2 Parent

L<ZHive::Lock::DLM>


=head2 Methods

=over 4

=item $s->down();

Decrement the semaphore by one

=item $s->up();

Increment the semaphore by one

=back
