package Redmirror::Device;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Exception;
use Redmirror::Template;

use XML::Twig;

sub _class_vars_serializable
{
	return {
		xml => 'any_t',
	};
}

sub _class_vars
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars() }
	};
}

sub get_twig
{
	my $self = shift;

	if (! $self->{xml}) {
		return undef;
	}

	my $twig = XML::Twig->new();
	$twig->parse($self->{xml});

	return $twig;
}

sub get_xml
{
	my $self = shift;

	return $self->{xml};
}

sub set_xml
{
	my ($self, $xml) = shift;

	$self->{xml} = $xml;
}

sub from_xml
{
	my $xml = shift;

	my $twig = XML::Twig->new();
	$twig->parse($xml);

	return from_twig($twig, $xml);
}

sub from_twig
{
	my ($twig, $xml) = @_;

	$xml //= $twig->sprint();

	my %class = (
			disk		=> 'Redmirror::Device::Disk',
			interface	=> 'Redmirror::Device::Interface'
		);

	my $gi = $twig->root->gi();
	my $root_class = $class{$gi};

	if (! $root_class) {
		throw("No supported class of type $gi found.");
	}

	my $device = $root_class->detect_from_twig($twig);
	$device->{xml} = $xml;

	return $device;
}

sub from_template
{
	my ($type, %vars) = @_;

	my $xml = Redmirror::Template::parse_template('devices', $type, %vars);

	return from_xml($xml);
}

1;
__END__

=head1 NAME

Redmirror::Device - Manage device objects.


=head1 SYNOPSIS

    use Redmirror::Device;

    my $device = Redmirror::Device::from_xml($xml);

=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $twig = $dev->get_twig();

Obtain an XML::Twig object from $dev->{xml}. if $dev->{xml} is not
defined, returns undef.


=item my $xml = $dev->get_xml();

Return the xml of $dev.


=item $dev->set_xml($xml);

set $dev->{xml} to $xml.


=item my $dev = Redmirror::Device::from_xml($xml);

Returns a device object from $xml. This method detects the appropriate
child class from the XML and its contents and returns it. For
example, if the XML is of a LVM thin device, it will use the device
path in $xml determine that it is an LVM thin device and return a
L<Redmirror::Device::Disk::DM::LVM::LV::Thin> object.


=item my $dev = Redmirror::Device::from_template($type, %vars);

Returns a device object of $type from the template variables %vars. See
L<Redmirror::Template> for more information.

=back
