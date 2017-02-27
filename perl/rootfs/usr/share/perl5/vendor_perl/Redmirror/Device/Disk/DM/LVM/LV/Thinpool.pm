use strict;
use warnings;

=head1 Thinpool.pm
=cut

package Redmirror::Device::Disk::DM::LVM::LV::Thinpool;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use Redmirror::Common;

use POSIX qw(strftime);

sub _class_vars_required
{
	return [ qw/vg name/ ];
}

sub lvcreate
{
	my $self = shift;
	my %args = @_;

	my $lv = Redmirror::Device::Disk::DM::LVM::LV::Thin->new(%args, vg => $self->{vg});

	my $txt = popen('lvcreate', '-An', '-n', $lv->{name}, '-T', $self->{vg}->get_name() . '/' . $self->{name}, -V, $lv->{size});

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return $lv;
}

1;
