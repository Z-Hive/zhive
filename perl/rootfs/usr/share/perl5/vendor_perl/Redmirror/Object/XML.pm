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

sub get_dot_hash
{
	my $self = shift;

	my @dots = _hash_to_dots($self->get_hash());

	my %ret;
	foreach my $string (@dots) {
		my ($key, $val) = split(/=/, $string);
		$ret{$key} = $val;
	}

	return \%ret;
}

sub get_hash
{
	my $self = shift;

	my $twig = $self->get_twig();

	return $self->_get_hash($twig);
}

sub _get_hash
{
	my ($self, @twigs) = @_;

	my %ret;

	if (! @twigs) {
		$self->throw("_get_hash cannot be called without children, this is a bug.");
	}

	foreach my $twig (@twigs) {
		my $tag = $twig->tag();
		if (defined($ret{$tag})) {
			$self->throw("Multiple children with the same tag are not currently supported tag = $tag", data => $twig->root()->sprint());
		}

		if ($tag eq '#PCDATA') {
			$ret{$tag} = $twig->text();
			next;
		}

		my @children = $twig->children();
		if (@children) {
			$ret{$tag} = $self->_get_hash(@children);
		}

		my $atts = $twig->atts() // {};
		foreach my $att (keys %$atts) {
			if (! defined($ret{$tag}{$att})) {
				$ret{$tag}{$att} = $atts->{$att};
			}
			else {
				$ret{$tag}{$att}{'#PARENT_ATTR'} = $atts->{$att};
			}
		}

		# Standalone tags with no attributes nor content nor children are ignored.
		# If we wish to change this behavior,  then somehow it needs to be defined.
		#$ret{$tag} //= undef;
	}

	return \%ret;
}

sub match_dots
{
	my ($self, @dots) = @_;

	my $dot_hash = $self->get_dot_hash();

	# Make sure each match filter that was passed matches at least one part
	# of this device. This has the convenient side effect of matching the
	# device if no matches were passed in case there is only one device of
	# that type.
	my $match_count = 0;
	foreach my $string (@dots) {
		my ($key, $val) = split(/=/, $string);
		foreach my $hashkey (keys %$dot_hash) {
			# If there is no $val, then only the value was passed. If any
			# $hashkey has the value $key, then we have a match.
			if (!$val) {
				if ($dot_hash->{$hashkey} eq $key) {
					$match_count++;
					last;
				}
			}
			elsif ($dot_hash->{$key} eq $val) {
				$match_count++;
				last;
			}
		}
	}

	if ($match_count == @dots) {
		return 1;
	}

	return 0;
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

# Note that this function modifies the incoming references by deleting the
# duplicate keys. The return value excludes any hashreferences which have
# no keys.
sub hash_dedupe
{
	my @hashes = @_;

	return @hashes if (@hashes == 1);

	my %matches;
	foreach my $hash (@hashes) {
		foreach my $key (keys %$hash) {
			$matches{"$key=$hash->{$key}"}++;
		}
	}

	foreach my $hash (@hashes) {
		foreach my $key (keys %$hash) {
			if ($matches{"$key=$hash->{$key}"} == @hashes) {
				delete($hash->{$key});
			}
		}
	}

	return grep { keys %$_ } @hashes;
}

sub _set_attr
{
	my ($self, $dotpath, $value, $twig) = @_;

	my @dots = split(/\./, $dotpath);

	my $tag = shift(@dots);
	my $twig_tag = $twig->tag();
	if ($twig_tag ne $tag) {
		$self->throw("tag mismatch ($twig_tag vs $tag)");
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

# Convert data structures like:
# { foo => { bar => [ "baz", { zot => "boom" } ] } }
# into:
# foo.bar.0=baz
# foo.bar.1.zot=boom
sub _hash_to_dots
{
	my $h = shift;

	if (!ref($h)) {
		$h //= '(undef)';
		return "=$h";
	}

	my @ret;
	if (ref($h) eq 'HASH') {
		foreach my $key (keys %$h) {
			push @ret, "$key.$_" foreach (_hash_to_dots($h->{$key}));
		}
	}
	if (ref($h) eq 'ARRAY') {
		my $key = 0;
		foreach (@$h) {
			push @ret, $key . ".$_" foreach (_hash_to_dots($h->[$key]));
			$key++;
		}
	}

	s/\.=/=/ foreach @ret;
	s/\.#PARENT_ATTR=/=/ foreach @ret;

	return @ret;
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
