package Redmirror::Device;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Exception;
use Redmirror::Template;
use Redmirror::Device::Interface;

use XML::Twig;

sub _class_vars_serializable
{
	return { xml => 'freetext_t' };
}

sub _class_vars
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars() },
		twig => 'XML::Twig'
	};
}

sub detect
{
	my ($class, %args) = @_;

	return $class->new(%args);
}

sub from_xml
{
	my ($class, $xml) = @_;

	my $twig = XML::Twig->new();
	$twig->parse($xml);

	return $class->from_twig($twig);
}

sub from_twig
{
	my ($class, $twig) = @_;

	if (ref($twig) eq 'XML::Twig') {
		$twig = $twig->root();
	}

	my %class = (
			disk		=> 'Redmirror::Device::Disk',
			interface	=> 'Redmirror::Device::Interface'
		);

	my $tag = $twig->tag();
	my $root_class = $class{$tag};

	# Default class
	$root_class //= $class;

	my $device = $root_class->detect(twig => $twig);

	return $device;
}

sub from_template
{
	my ($class, %vars) = @_;

	my $xml = Redmirror::Template::parse_template('devices', $vars{type}, %vars);

	return Redmirror::Device->from_xml($xml);
}

sub get_twig
{
	my $self = shift;

	if (! defined($self->{twig}) && defined($self->{xml})) {
		$self->{twig} = XML::Twig->new();
		$self->{twig}->parse($self->{xml});
		delete($self->{xml});
	}

	return $self->{twig};
}

sub get_xml
{
	my $self = shift;

	my $twig = $self->get_twig();

	return undef unless defined($twig);
	return $twig->sprint();
}

sub set_xml
{
	my ($self, $xml) = shift;

	my $twig = XML::Twig->new();
	$twig->parse($xml);

	return $self->{twig} = $twig;
}

sub set_twig
{
	my ($self, $twig) = @_;

	delete($self->{xml});

	return $self->{twig} = $twig;
}

sub set_attr
{
	my ($self, %attrs) = @_;

	foreach my $dotpath (keys %attrs) {
		$self->_set_attr($dotpath, $attrs{$dotpath}, $self->get_twig());
	}
}

sub del_attr
{
	my ($self, @attrs) = @_;

	foreach my $dotpath (@attrs) {
		$self->_set_attr($dotpath, undef, $self->get_twig());
	}
}

sub _set_attr
{
	my ($self, $dotpath, $value, $twig) = @_;

	my @dots = split(/\./, $dotpath);

	my $tag = shift(@dots);
	if ($twig->tag() ne $tag) {
		$self->throw("tag mismatch");
	}

	if (@dots == 1) {
		if (defined($value)) {
			$twig->set_att($dots[0], $value);
		}
		else {
			$twig->del_att($dots[0]);
			if (! keys %{ $twig->atts() } && (!defined($twig->text()) || $twig->text() eq '')) {
				$twig->delete();
			}
		}
	}
	else {
		my @children = $twig->children($dots[0]);
		if (@children > 1) {
			$self->throw("Setting attributes where there are multiple tags with the same name (tag = '$dots[0]') is not supported.", data => $twig->sprint());
		}
		elsif (@children == 0) {
			$self->throw("Could not find children with tag of '$dots[0]'.", data => $twig->sprint());
		}

		return $self->_set_attr(join('.', @dots), $value, $children[0]);
	}
}

sub detach_twig
{
	my $self = shift;

	my $twig = $self->get_twig();
	if ($twig->parent() || $twig->sibling(-1) || $twig->sibling(1)) {
		$self->{twig} = $twig->copy();
	}

	return $self;
}

sub pre_attach
{
	return 1;
}

sub post_detach
{
	return 1;
}

sub fixup_twig
{
	return 1;
}

sub TO_JSON
{
	my $self = shift;

	if (! defined($self->{xml})) {
		my $xml = $self->get_xml();
		$self->{xml} = $xml if (defined($xml));
	}

	return $self->SUPER::TO_JSON();
}

1;
__END__

=head1 NAME

Redmirror::Device - Manage device objects.


=head1 SYNOPSIS

    use Redmirror::Device;

    my $device = Redmirror::Device->from_xml($xml);


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4

=item my $dev = Redmirror::Device->detect(I<%vars>);

Detect the Redmirror::Device class and returns it. Since this method is
in the base class, it will return a generic Redmirror::Device object.


=item my $dev = Redmirror::Device->from_xml(I<$xml>);

Returns a device object from I<$xml>. This method detects the appropriate
child class from the XML and its contents and returns it. For
example, if the XML is of a LVM thin device, it will use the device
path in I<$xml> determine that it is an LVM thin device and return a
L<Redmirror::Device::Disk::DM::LVM::LV::Thin> object.


=item my $dev = Redmirror::Device->from_twig(I<$twig>);

Returns a device object from I<$twig>. This method detects the appropriate
child class from the I<$twig> and its contents and returns it. For
example, if the I<$twig> is of a LVM thin device, it will use the device
path in I<$twig> determine that it is an LVM thin device and return a
L<Redmirror::Device::Disk::DM::LVM::LV::Thin> object.


=item my $dev = Redmirror::Device->from_template(I<$type>, I<%vars>);

Returns a device object of I<$type> from the template variables I<%vars>. See
L<Redmirror::Template> for more information.


=item my $twig = $dev->get_twig();

Returns $dev->{twig}.
Obtain an XML::Twig object from $dev->{xml}. if $dev->{xml} is not
defined, returns undef.


=item my $xml = $dev->get_xml();

Returns the XML derived from $dev->{twig}.


=item $dev->set_xml(I<$xml>);

Updated $dev->{twig} using I<$xml>.


=item $dev->pre_attach();

Some Devices have pre_attach methods. Not all devices need it, so we
create a stump method in the base class that does nothing.


=item $dev->post_detach();

Some Devices have post_detach methods. Not all devices need it, so we
create a stump method in the base class that does nothing.

=back
