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

	my $txt;

	popen3(
		[ 'lvcreate', '-An',
			'-n', $args{name},
			'-T', $self->{vg}->get_name() . '/' . $self->{name},
			'-V', $args{size} ],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	delete $args{size};

	my $lv = Redmirror::Device::Disk::DM::LVM::LV::Thin->new(%args, vg => $self->{vg});

	return $lv;
}

1;
