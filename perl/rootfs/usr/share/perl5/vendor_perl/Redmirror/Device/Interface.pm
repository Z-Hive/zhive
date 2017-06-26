package Redmirror::Device::Interface;
use parent 'Redmirror::Device';

use strict;
use warnings;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		mac		=> 'mac_t',
		source	=> 'name_t',
		type	=> 'name_t',
	};
}

sub set_mac
{
	my ($self, $mac) = @_;

	my $twig = $self->get_twig();

	$twig->first_child('mac')->set_att('address', $mac);

	return 1;
}

sub get_mac
{
	my $self = shift;

	my $twig = $self->get_twig();

	return $twig->first_child('mac')->att('address');
}

sub delete_mac
{
	my $self = shift;

	my $twig = $self->get_twig();

	$twig->first_child('mac')->delete();

	return 1;
}

1;
__END__
