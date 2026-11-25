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

package ZHive::Lock::DLM;
use parent 'ZHive::Object';

use strict;
use warnings;

use DLM::Client qw/LKM_EXMODE LKF_NOQUEUE/;

use ZHive::Exception;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars
{
	my $self = shift;

	return {
		name => 'name_t',
		%{ $self->SUPER::_class_vars() },
	};
}

sub _class_vars_required
{
	return [ 'name' ];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (! defined($args{name})) {
		throw("Missing required argument name");
	}

	if (length($args{name}) > 60) {
		throw("Name must be 60 characters or less");
	}

	return $class->SUPER::new(%args);
}

sub lock
{
	my ($self, $mode, $flags) = @_;

	if (ref($self) eq __PACKAGE__ && $self->{_id}) {
		$self->throw(__PACKAGE__ . ": You must release a lock before you can be granted a new one.");
	}

	$self->{_lock} //= $self->{name};

	$mode //= LKM_EXMODE;
	$flags //= 0;

	$self->{_id} = 0;
	if (DLM::Client::lock_resource($self->{_lock}, $mode, $flags, $self->{_id}) == 0) {
		return 1;
	}

	return 0;
}

sub unlock
{
	my $self = shift;

	if (! $self->{_id}) {
		return 0;
	}

	if (DLM::Client::unlock_resource($self->{_id}) == 0) {
		delete($self->{_id});
		return 1;
	}

	$self->throw("Failed to unlock $self->{_lock} with id $self->{_id}: $!");
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub DESTROY
{
	my $self = shift;

	# Only attempt unlock if we actually hold the lock; unlock() throws when
	# _id is absent, which surfaces as a warning during global destruction.
	return unless $self->{_id};
	eval { $self->unlock() };
}

1;
__END__

=head1 NAME

ZHive::Lock::DLM - Manage DLM locks for the purpose of serializing
processes across the cluster


=head1 SYNOPSIS

    use ZHive::Lock::DLM;
    $l = ZHive::Lock::DLM->new(name => '$lockname');
    $l->lock();


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $l = ZHive::Lock::DLM->new(name => '$lockname');

Returns a L<ZHive::Lock::DLM> object

=over 4

=item B<name> I<name>

The name of the lock to be used

=back


=item $l->lock(MODE, FLAGS);

Obtain a lock with the given mode and flags. Default mode is LKM_EXMODE.

Allowed modes:

=over 4

=item B<LKM_NLMODE>

NULL Lock

=item B<LKM_CRMODE>

Concurrent read

=item B<LKM_CWMODE>

Concurrent write

=item B<LKM_PRMODE>

Protected read

=item B<LKM_PWMODE>

Protected write

=item B<LKM_EXMODE>

Exclusive

=back


Allowed Flags:

=over 4

=item B<LKF_NOQUEUE>

Don't queue the lock. If it cannot be granted return -EAGAIN

=back


=item $l->unlock();

Release lock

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
