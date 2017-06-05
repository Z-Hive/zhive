package Redmirror::HV;
use parent 'Redmirror::Object';

use strict;
use warnings;

sub _class_vars_serializable
{
	return {
		hv_name					=> 'hostname_t',
		hv_resources_running	=> 'int_t',
		hv_online				=> 'int_t',
		hv_node_id				=> 'int_t',
		hv_is_dc				=> 'int_t',
		hv_maint_mode			=> 'int_t',
		hv_standby				=> 'int_t',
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
	return [ qw/hv_name/ ];
}

sub _api_local
{
	return { get_name => 1 };
}

sub get_name
{
	my $self = shift;

	return $self->{hv_name};
}

1;
__END__

=head1 NAME

Redmirror::HV - Manage Redmirror hypervisor objects


=head1 SYNOPSIS

    use Redmirror::HV;

    $hv = Redmirror::HV->new(hv_name => $name);


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $name = $hv->get_name();

Returns the name of $hv

=back
