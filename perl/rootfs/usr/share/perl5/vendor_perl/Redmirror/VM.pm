package Redmirror::VM;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror;
use Redmirror::Common;
use Redmirror::Device::Disk;

use XML::LibXML::Simple;

sub _class_api_methods
{
	return [
		qw(
			migrate
			assign
			start
			stop
			cleanup
			get_name
		)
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

sub _api_local
{
	return { get_name => 1 };
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() }
	};
}

sub _class_vars_required
{
	return [ qw/vm_name/ ];
}

sub assign
{
	my ($self, $hv) = @_;

	popen('vm-assign', '--host', $hv, $self->{vm_name});

	return !($? >> 8);
}

sub migrate
{
	my ($self, @args) = @_;

	popen('vm-migrate', $self->{vm_name});

	return !($? >> 8);
}

sub start
{
	my ($self, @args) = @_;

	popen('vm-start', $self->{vm_name});

	return !($? >> 8);
}

sub stop
{
	my ($self, @args) = @_;

	popen('vm-stop', $self->{vm_name});

	return !($? >> 8);
}

sub cleanup
{
	my ($self, @args) = @_;

	popen('vm-cleanup', $self->{vm_name});

	return !($? >> 8);
}

sub snapshot
{
	my ($self, %args) = @_;

	$args{date} //= Redmirror::Device::Disk::_snapshot_date();

	foreach my $disk ($self->get_disks()) {
		$disk->snapshot(%args);
	}
}

sub get_vm_by_name
{
	my ($class, $name) = @_;

	my $vm = $class->new(vm_name => $name);

	if (! -e $vm->crm_attr(type => 'instance', key => 'config')) {
		throw("$name does not have a libvirt configuration on this host!");
	}

	return $vm;
}

sub get_name
{
	my $self = shift;

	return $self->{vm_name};
}

sub get_disks {
	my $self = shift;

	my $dev_tree = $self->_device_tree();
	
	return () unless defined $dev_tree;

	return map { Redmirror::Device::Disk->detect(dev => $_->{source}->{dev}) }
				grep { defined($_->{source}) } @{ $dev_tree->{disk} };
}

sub crm_attr
{
	my ($self, %opts) = @_;

	my $type = $opts{type};
	my $key = $opts{key};

	my $xml_err = '';
	my $xml;
	popen3([ qw/crm_resource -q -r/, $self->{vm_name} ], undef, \$xml, \$xml_err);
	if (($? >> 8) != 0) {
		$self->throw("$xml_err: $xml");
	}

	$xml =~ s/^\s*[^<]+//s;
	$xml = XMLin($xml, ForceArray => [ 'nvpair', 'op' ]);

	if ($type eq 'meta') {
		$xml = $xml->{meta_attributes}->{nvpair};
	}
	elsif ($type eq 'op') {
		$xml = $xml->{operations}->{op};
	}
	elsif ($type eq 'util') {
		$xml = $xml->{utilization}->{nvpair};
	}
	elsif ($type eq 'instance') {
		$xml = $xml->{instance_attributes}->{nvpair};
	}
	else {
		$self->throw("Unsupported type $type.");
	}

	if (!defined($key)) {
		$self->throw("Option 'key' is required.");
	}

	my @key = split(/,/, $key);

	do {
		my $k = shift @key;

		if (defined($xml->{$k})) {
			$xml = $xml->{$k};
		}
	} while (@key);

	my $value;
	if (ref($xml) eq 'HASH') {
		$value = $xml->{value};
	}
	else {
		$value = $xml;
	}

	return $value;
}

sub get_xml
{
	my $self = shift;

	my $virt = Redmirror::libvirt();

	my $dom = $self->{_dom} = eval { $virt->get_domain_by_name($self->{vm_name}) };
	if (!$dom) {
		$self->throw("Couldn't obtain domain object for $self->{vm_name}: $@");
	}


	my ($xml, $dom_tree);
	eval {
		$xml = $dom->get_xml_description();
		$dom_tree = XMLin($xml, ForceArray => [ qw/disk device controller interface serial input video graphics console/ ]);
	};

	if ($@) {
		$self->throw("Unable to parse XML for $self->{vm_name}: $@: $xml");
		return undef;
	}

	return $dom_tree;
}

sub _device_tree
{
	my $self = shift;

	my $xml = $self->get_xml();
	my $dev_tree = $xml->{devices};

	return $dev_tree;
}

1;
