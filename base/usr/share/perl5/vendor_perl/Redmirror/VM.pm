package Redmirror::VM;

use Redmirror::Object;

use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Common;
use Data::Dumper;

sub _class_api_methods
{
	return [
		qw/migrate
		assign
		start
		stop
		cleanup
		/
	];
}

sub _class_vars_serializable
{
	return {
		vm_name			=> 'hostname_t',
		vm_assignment	=> 'hostname_t',
		vm_location		=> 'hostname_t',
		vm_running		=> 'int_t',
		vm_unmanaged	=> 'int_t',
		vm_failed		=> 'int_t',
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
	};
}

sub _class_vars_required
{
	return [ qw/vm_name/ ];
}

sub assign
{
	my $self = shift;
	my $hv = shift;

	popen('vm-assign', '--host', $hv, $self->{vm_name});

	return !($? >> 8);
}

sub migrate
{
	my $self = shift;
	my @args = @_;

	popen('vm-migrate', $self->{vm_name});

	return !($? >> 8);
}

sub start
{
	my $self = shift;
	my @args = @_;

	popen('vm-start', $self->{vm_name});

	return !($? >> 8);
}

sub stop
{
	my $self = shift;
	my @args = @_;

	popen('vm-stop', $self->{vm_name});

	return !($? >> 8);
}

sub cleanup
{
	my $self = shift;
	my @args = @_;

	popen('vm-cleanup', $self->{vm_name});

	return !($? >> 8);
}

1;
