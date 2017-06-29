package Redmirror::Object::XML;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Exception;

use XML::Twig;

sub _class_vars_serializable
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars_serializable() },
		xml => 'freetext_t'
	};
}

sub _class_vars
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars() },
		twig => 'XML::Twig::Elt'
	};
}

sub set_twig
{
	my ($self, $twig) = @_;

	delete($self->{xml});

	if (! defined($twig)) {
		delete($self->{twig});
		delete($self->{_twig_root});
		return undef;
	}
	elsif (ref($twig) eq 'XML::Twig::Elt') {
		# Keep a reference to the root. If we don't, then there is a bug on the
		# next XML::Twig->parse($xml) which loses the root.
		$self->{_twig_root} = $twig->root();
		return $self->{twig} = $twig;
	}
	else {
		$self->throw("Unknown class for Twig: " . ref($twig));
	}
}

# The "xml" attribute is not deserialized into a Twig, but calling get_twig
# or get_xml will delete the "xml" attribute and replace it with a twig.
# "xml" and "twig" should not be accessed directly.
sub get_twig
{
	my $self = shift;

	if (! defined($self->{twig}) && defined($self->{xml})) {
		my $twig = XML::Twig->new();
		$twig->parse($self->{xml});
		$self->set_twig($twig);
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
	my ($self, $xml) = @_;

	my $twig = XML::Twig->new();
	$twig->parse($xml);

	return $self->set_twig($twig->root());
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

sub TO_JSON
{
	my $self = shift;

	# We serialize the twig by passing the xml.
	if (defined($self->{twig}) && ! defined($self->{xml})) {
		my $xml = $self->get_xml();
		$self->{xml} = $xml if (defined($xml));
	}

	return $self->SUPER::TO_JSON();
}

1;
__END__

=head1 NAME

Redmirror::Object::XML - Manage objects that use XML


=head1 SYNOPSIS

    use Redmirror::Object::XML;

    my $obj = Redmirror::Object::XML->new(xml => $xml);


=head2 Parent

L<Redmirror::Object>


=head2 Methods

=over 4


=item $obj->set_twig(I<$twig>);

Update $obj->{twig} using I<$twig>.


=item my $twig = $obj->get_twig();

Returns $obj->{twig}.
Obtain an XML::Twig object from $obj->{xml}. if $obj->{xml} is not
defined, returns undef.


=item $obj->set_xml(I<$xml>);

Update $obj->{twig} using I<$xml>.


=item my $xml = $obj->get_xml();

Returns the XML derived from $obj->{twig}.


=item $obj->set_attr(I<%attrs>);

Set the specified attributes. If an attribute does not exist, it will be
added. The key of the hash is the dotted heirarchy of the device's XML
and the value is what to set that attribute to (e.g. disk.alias.name =>
'virtio-disk0' would set disk.alias.name to virtio-disk0).


=item $obj->del_attr(I<@attrs>);

Delete the specified attributes. Attributes are in the dotted heirarchy
format as seen in set_attr(), but the value is omitted.

=back
