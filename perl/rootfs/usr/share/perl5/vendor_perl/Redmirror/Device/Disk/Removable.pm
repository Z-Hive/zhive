package Redmirror::Device::Disk::Removable;
use parent 'Redmirror::Device::Disk';

use strict;
use warnings;

sub insert
{
	my ($self, $media) = @_;

	my $twig = $self->get_twig();

	my $target = $twig->first_child('target');
	$target->set_att('tray', 'closed');

	my $source = $twig->first_child('source');
	if (defined($source)) {
		my $dev = $source->att('file');
		$dev //= $source->att('dev');
		
		$self->throw("There is already media in this removable device: $dev");
	}

	$twig->insert_new_elt('last_child', 'source', { file => $media });

	return 1;
}

sub eject
{
	my $self = shift;

	my $twig = $self->get_twig();

	my $source = $twig->first_child('source');

	my $dev;
	if (defined($source)) {
		$dev = $source->att('file');
		$dev //= $source->att('dev');

		$source->delete();
	}

	return $dev;
}

sub has_media
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $source = $twig->first_child('source');

	return 1 if defined($source);
	return 0;
}

1;
__END__

=head1 NAME

Redmirror::Device::Removable - Manage removable devices, such as CDROMs


=head1 SYNPOSIS

    use Redmirror::Device::Removable;

    my $device = Redmirror::Device->from_xml($xml);
    my $disk = $device->eject();


=head2 Parent

L<Redmirror::Device>


=head2 Methods

=over 4

=item $dev->insert(I<$path>);

Update the XML of $dev to use the source media I<$path>.

Throws if $dev has a source already, otherwise returns 1.


=item my $path = $dev->eject();

Remove the source media from the XML of $dev.

Returns the path of the media or undefined if none exists.

=back
