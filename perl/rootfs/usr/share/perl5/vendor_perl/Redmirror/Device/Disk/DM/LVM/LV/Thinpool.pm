package Redmirror::Device::Disk::DM::LVM::LV::Thinpool;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use strict;
use warnings;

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

	return Redmirror::Device::Disk::DM::LVM::LV::Thin->new(%args, vg => $self->{vg});
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM::LV::Thinpool - Manage an LVM thinpool


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM::LV::Thinpool;

    $thinpool = Redmirror::Device::Disk::DM::LVM::LV::Thinpool->new(vg => $vg, name => $name);
    $lvthin = $thinpool->lvcreate(name => $name, size => $size);


=head2 Parent

L<Redmirror::Device::Disk::DM::LVM::LV>


=head2 Methods

=over 4

=item my $lvthin = $thinpool->lvcreate(%opts);

Creates and returns a L<Redmirror::Device::Disk::DM::LVM::LV::Thin> object. Allowed arguments are:

=over 4

=item name => I<name>

Name of thin volume

=item size => I<size>[BSKMGTPE]

Size of thin volume. Default unit is M.

=back

=back
