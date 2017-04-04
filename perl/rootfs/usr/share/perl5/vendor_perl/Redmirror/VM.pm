package Redmirror::VM;

use Redmirror::Object;

use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Device::Disk;
use Redmirror::Common;
use XML::LibXML::Simple;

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
		_virt => "Sys::Virt",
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

sub _device_tree
{
	my $self = shift;

	if (!defined($self->{_virt})) {
		Fatal("_virt is undefined for $self->{vm_name}.");
	}

	my $dom = $self->{_dom} = eval { $self->{_virt}->get_domain_by_name($self->{vm_name}) };
	if (!$dom) {
		$self->throw("Couldn't obtain domain object for $self->{vm_name}: $@");
	}

	my $xml = $dom->get_xml_description();

	my $dom_tree;
	eval { $dom_tree = XMLin($xml, ForceArray => [ qw/disk device controller interface serial input video graphics console/ ]) };

	if ($@) {
		Error("Unable to parse XML for $self->{vm_name}", $@, $xml);
		return undef;
	}

	my $dev_tree =  $dom_tree->{devices};

	return $dev_tree;
}

sub disks {
	my $self = shift;

	my $dev_tree = $self->_device_tree();
	
	return () unless defined $dev_tree;

	return map { Redmirror::Device::Disk->detect(dev => $_->{source}->{dev}) }
				grep { defined($_->{source}) } @{ $dev_tree->{disk} };
}

1;
