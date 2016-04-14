use strict;
use warnings;

package Redmirror::VM;
use base 'Redmirror';

sub get_types
{
	my $self = shift;

	return {
			%{ $self->SUPER::get_types() },
			uuid => qr/[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}/
		};
}

sub get_var_types
{
	my $self = shift;

	return {
			%{ $self->SUPER::get_var_types() },
			name	=> 'name_t',
			disks	=> 'ARRAY',
			nets	=> 'ARRAY'
		};
}

1;
