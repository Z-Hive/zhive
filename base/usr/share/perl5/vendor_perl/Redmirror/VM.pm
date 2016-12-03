package Redmirror::VM;

use Redmirror::Object;

use parent 'Redmirror::Object';

use strict;
use warnings;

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

1;
