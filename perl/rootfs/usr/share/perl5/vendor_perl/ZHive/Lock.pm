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

package ZHive::Lock;
use parent 'ZHive::Object';

use strict;
use warnings;

use Fcntl qw(:flock);

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars
{
	my $self = shift;

	return {
		file => 'path_t',
		mode => 'file_mode_t',
		%{ $self->SUPER::_class_vars() },
	};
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

	return $self->{_fh} if $self->{_fh};

	CORE::open(my $fh, $self->{mode}, $self->{file})
		or $self->throw($self->{file} . ": $!");

	return $self->{_fh} = $fh;
}

sub close
{
	my $self = shift;

	CORE::close($self->{_fh}) if defined($self->{_fh});
	delete($self->{_fh});
}

sub lock
{
	my ($self, $op) = @_;

	$op //= LOCK_EX;

	flock($self->open(), $op) or $self->throw("Cannot lock $self->{file}: $!");
}

sub unlock
{
	my $self = shift;

	my $fh = $self->{_fh};
	if (! defined($fh)) {
		$self->throw("The file handle for lock $self->{file} is not open! Did you lock?");
	}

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

	$args{mode} //= '>>';

	return $class->SUPER::new(%args);
}

1;
__END__

=head1 NAME

ZHive::Lock - Manage lockfiles for the purpose of synchronizing processes
and exclusive file use


=head1 SYNOPSIS

    use ZHive::Lock;
    $l = ZHive::Lock->new(file => '>$lockfile');
    $l->lock();


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $l = ZHive::Lock->new(file => '>$lockfile');

Returns a ZHive::Lock with a file descriptor to the provided file

=over 4

=item B<file> "I<MODE>$lockfile"

Lockfile to be used for locking using given I<MODE>. Supported modes are '>',
'>>', and '<'

=back


=item $l->open();

Open lockfile


=item $l->close();

Close lockfile


=item $l->lock(MODE);

Obtain a lock on the lockfile given a mode. Default mode is
LOCK_EX. Allowed modes:

=over 4

=item B<LOCK_SH>

Shared lock

=item B<LOCK_EX>

Exclusive lock

=item B<LOCK_NB> | B<(LOCK_SH|LOCK_EX)>

If Bitwise-or'd with LOCK_SH or LOCK_EX, returns immediately rather than
blocking waiting for the lock. $? >> 8 will have the result of the lock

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
