package Redmirror::VM::Snapshot;
use parent 'Redmirror::VM';

use strict;
use warnings;

use Redmirror::Exception;

sub _class_api_methods
{
	return [
		qw(
		)
	];
}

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
		twig => 'XML::Twig'
	};
}


sub _class_vars_required
{
	my $self = shift;

	return [
		@{ $self->SUPER::_class_vars_required() },
		qw/xml/
	];
}

sub new
{
	my ($class, %args) = @_;

	my $twig = XML::Twig->new();
	$twig->parse($args{xml});

	$args{vm_name} = $twig->root->first_child_text('name');

	return $class->SUPER::new(%args);
}

# We overload for the use of _find_devices so that modifications to the
# twig directly modifies the XML loaded into the snapshot object. This
# facilitates easy define as a new VM after modification.
sub find_devices
{
	my ($self, @args) = @_;

	return $self->_find_devices(@args);
}

sub set_name
{
	my ($self, $name) = @_;

	$self->get_twig()->root()->first_child('name')->set_text($name);
}

sub delete_uuid
{
	my $self = shift;

	$self->get_twig()->root()->first_child('uuid')->delete();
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

sub get_snapshot
{
	my ($class, $snapshot) = @_;

	my ($date, $tag, $name) = split('_', $snapshot);

	my $xml = Redmirror::VM::get_snapshot_xml($name, $date, $tag);

	return Redmirror::VM::Snapshot->new(xml => $xml);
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
