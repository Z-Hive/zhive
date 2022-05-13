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

package ZHive::Lock::Semaphore;
use parent 'ZHive::Lock';

use File::Temp qw(tempfile);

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

sub init
{
	my ($self, $n) = @_;

	# We create a temp file to initialize the semaphore in case there is a race
	# where multiple programs are trying to initialize the same semaphore at the
	# same time, which shouldn't happen.
	my ($fh, $temp) = tempfile("__zhive_$self->{name}XXXXXX", DIR => '/var/lock');
	print $fh "$n\n";
	close($fh);

	if (-e $self->{file}) {
		unlink($temp);
		$self->throw("The semaphore $self->{name} already exists ($self->{file})!");
	}

	rename($temp, $self->{file});
}

sub down
{
	my $self = shift;

	my $fh = $self->open();

	my $done = 0;
	while (! $done) {
		$self->lock();

		seek($fh, 0, 0);

		my $sem_num = <$fh>;
		chomp($sem_num) // 0;

		if ($sem_num !~ m/^\d+$/) {
			$self->throw("Semaphore is not a number: $sem_num");
		}

		if ($sem_num > 0) {
			truncate($fh, 0);
			seek($fh, 0, 0);
			print $fh $sem_num-1 . "\n";
			$done = 1;
		}

		$self->unlock();

		if (! $done) {
			# We could just sleep, but we re-read to see if there is a
			# posibility of success on the next locking iteration to
			# prevent lock starvation.
			do {
				seek($fh, 0, 0);
				$sem_num = <$fh>;
				chomp($sem_num);
				select(undef, undef, undef, 0.1) if ! $sem_num;
			} while (! $sem_num);
		}
	}

	return 1;
}

sub up
{
	my ($self, $n) = @_;

	$n //= 1;

	my $fh = $self->open();

	$self->lock();

	seek($fh, 0, 0);

	my $sem_num = <$fh> // 0;
	chomp($sem_num);

	if ($sem_num !~ m/^\d+$/) {
		$self->throw("Semaphore is not a number: $sem_num");
	}

	truncate($fh, 0);
	seek($fh, 0, 0);
	print $fh $sem_num+$n . "\n";

	$self->unlock();

	return 1;
}

sub delete
{
	my $self = shift;

	unlink($self->{file});

	return 1;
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

	$args{mode} = '+<';

	my $file = "/var/lock/__zhive_$args{name}";

	$args{file} = $file;

	return $class->SUPER::new(%args);
}

1;
__END__

=head1 NAME

ZHive::Lock::Semaphore - Manage semaphores for the purpose of
synchronizing processes and exclusive file use


=head1 SYNOPSIS

    use ZHive::Lock::Semaphore;

    $s = ZHive::Lock::Semaphore->new(name => $sem_name);
    $s->init(4);
    $s->down();
    // do something
    $s->up();


=head2 Parent

L<ZHive::Lock>


=head2 Methods

=over 4

=item $s->init(I<N>);

Initialize the the semaphore with the value of I<N>

=item $s->down();

Decrement the semaphore by one

=item $s->up();

Increment the semaphore by one

=item $s->delete();

Delete the semaphore

=back
