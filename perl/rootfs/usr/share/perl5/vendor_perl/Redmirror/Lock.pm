package Redmirror::Lock;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Fcntl qw(:flock);

sub _class_vars
{
	return { file => 'open_path_t' };
}

sub _class_vars_required
{
	return [ 'file' ];
}

sub new
{
	my ($class, %args) = @_;

	my $obj = $class->SUPER::new(%args);

	$obj->open();

	return $obj;
}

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

1;
__END__

=head1 NAME

Redmirror::Lock

=head1 SYNOPSIS

    use Redmirror::Lock;
	lock(
