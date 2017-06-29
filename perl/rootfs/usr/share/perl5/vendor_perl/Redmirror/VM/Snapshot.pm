package Redmirror::VM::Snapshot;
use parent 'Redmirror::VM';

use strict;
use warnings;

use Redmirror::Exception;

# Don't inheret VM's API methods
sub _class_api_methods
{
	return [
		qw(
		)
	];
}

sub new
{
	my ($class, %args) = @_;

	if (! defined($args{xml})) {
		throw("Redmirror::VM::Snapsot: 'xml' is a required attribute");
	}

	my $twig = XML::Twig->new();
	$twig->parse($args{xml});
	$twig = $twig->root();

	delete($args{xml});
	$args{vm_name} = $twig->first_child_text('name');

	return $class->SUPER::new(%args, twig => $twig);
}

sub set_name
{
	my ($self, $name) = @_;

	$self->get_twig()->first_child('name')->set_text($name);
}

sub delete_uuid
{
	my $self = shift;

	$self->get_twig()->first_child('uuid')->delete();
}

sub get_snapshot
{
	my ($class, $snapshot) = @_;

	my ($date, $tag, $name) = split('_', $snapshot);

	my $xml = Redmirror::VM::get_snapshot_xml($name, $date, $tag);

	return Redmirror::VM::Snapshot->new(xml => $xml);
}

1;
__END__
