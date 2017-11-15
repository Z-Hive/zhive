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

package Redmirror::Lock;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Fcntl qw(:flock);

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars
{
	return { file => 'open_path_t' };
}

sub _class_vars_required
{
	return [ 'file' ];
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub open
{
	my $self = shift;

	open(my $fh, $self->{file})
		or $self->throw($self->{file} . ": $!");

	return $self->{_fh} = $fh;
}

sub close
{
	my $self = shift;

	close($self->{_fh}) if defined($self->{_fh});
	delete($self->{_fh});
}

sub lock
{
	my ($self, $op) = @_;

	my $fh = $self->{_fh};
	$op //= LOCK_EX;

	flock($fh, $op) or $self->throw("Cannot lock $self->{file}: $!");
}

sub unlock
{
	my $self = shift;

	my $fh = $self->{_fh};

	flock($fh, LOCK_UN) or $self->throw("Cannot unlock $self->{file}: $!");
}

sub DESTROY
{
	my $self = shift;

	eval { $self->unlock(); };
	eval { $self->close(); };
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $obj = $class->SUPER::new(%args);

	$obj->open();

	return $obj;
}

1;
__END__

=head1 NAME

Redmirror::Lock - Manage lockfiles for the purpose of synchronizing processes and exclusive file use.


=head1 SYNOPSIS

    use Redmirror::Lock;
    $l = Redmirror::Lock->new(file => '>$lockfile');
    $l->lock();


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $l = Redmirror::Lock->new(file => '>$lockfile');

Returns a Redmirror::Lock with a file descriptor to the provided file.

=over 4

=item file => ">$lockfile"

Lockfile to be used for locking, including mode. Supported modes are '>',
'>>', and '<'.

=back


=item $l->open();

Open the lockfile provided in new();


=item $l->close();

Close the lockfile provided in new();


=item $l->lock(MODE);

Obtain a lock on the lockfile given a mode. Default mode is
LOCK_EX. Allowed modes:

=over 4

=item LOCK_SH

Shared lock

=item LOCK_EX

Exclusive lock

=item LOCK_NB | (LOCK_SH|LOCK_EX)

If Bitwise-or'd with LOCK_SH or LOCK_EX, returns immediately rather than
blocking waiting for the lock. $? >> 8 will have the result of the lock.

=back


=item $l->unlock();

Release the lock on the lockfile.

=back
