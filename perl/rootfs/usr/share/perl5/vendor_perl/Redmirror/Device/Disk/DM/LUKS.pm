package Redmirror::Device::Disk::DM::LUKS;
use parent 'Redmirror::Device::Disk::DM';

use strict;
use warnings;

sub resize
{
	my ($self, $size) = @_;

	my $ll_dev = $self->get_ll_dev();
	$ll_dev->resize($size);

	my $txt = '';
	popen3([ qw/crytpsetup resize/, $self->get_path() ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

sub get_ll_dev
{
	my $self = shift;

	my ($major, $minor) = split(/:/, [ $self->get_table() ]->[7]);

	return Redmirror::Device::Disk->detect(major => $major, minor => $minor);
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LUKS - Manage a DM LUKS object


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LUKS;


=head2 Parent

L<Redmirror::Device::Disk::DM>


=head2 Methods

=over 4

=item $luks->resize($size);

Resize lower level device and then $luks


=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks

=back

See L<Redmirror::Device::Disk::DM> for more available methods
