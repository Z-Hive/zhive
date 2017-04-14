package Redmirror::Device::Disk::DM::LUKS;
use parent 'Redmirror::Device::Disk::DM';

use strict;
use warnings;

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

=head2 Methods

=over 4

=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks

=back

See Redmirror::Device::Disk::DM for more available methods
