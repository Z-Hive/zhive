package Redmirror::Libvirt;

use strict;
use warnings;

use Sys::Virt;

sub _class_vars
{
	my $self = shift;

	return { uri => 'url_t' };
}

sub new
{
	my ($class, @args) = @_;
	my $self = $class->SUPER::new(@args);
	$self->{uri} //= 'qemu:///system';
	$self->{_virt} = Sys::Virt->new(uri => $self->{uri});

	return $self;
}

1;
