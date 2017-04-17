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

sub _class_templates
{
	return {
		bridge => q(
			<interface type='bridge'>
				<mac address='$mac_addr'/>
				<source bridge='$src'/>
				<model type='virtio'/>
				<driver name='vhost' queues='4'/>
			</interface>
		)
	}
}

1;
__END__
