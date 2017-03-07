use strict;
use warnings;

=head1 LUKS.pm
=cut

package Redmirror::Device::Disk::DM::LUKS;
use parent 'Redmirror::Device::Disk::DM';

sub get_ll_dev
{
	my $self = shift;

	my ($major, $minor) = split(/:/, [ $self->get_table() ]->[7]);

	return Redmirror::Device::Disk::detect(major => $major, minor => $minor);
}

1;
