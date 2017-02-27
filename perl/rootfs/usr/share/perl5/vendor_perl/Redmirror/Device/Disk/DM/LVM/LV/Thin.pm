use strict;
use warnings;

=head1 Thin.pm
=cut

package Redmirror::Device::Disk::DM::LVM::LV::Thin;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use Redmirror::Common;

sub _class_vars_required
{
	return [ qw/name size/ ];
}

sub lvsnapshot
{
	my $self = shift;
	my %args = @_;

	if (not $args{name}) {
		$self->throw("Name is required to create a snapshot.");
	}

	# Default behavior is to activate snapshot (-kn sets skip activation to no).
	my $flag = '-kn';
	if (defined($args{skipactive}) && $args{skipactive} == 1) {
		$flag = '-ky';
	}

	my $newlv = Redmirror::Device::Disk::DM::LVM::LV::Thin->new(name => $args{name}, size => $self->{size}, vg => $self->{vg});
	my $txt = popen('lvcreate', $flag, '-An', '-s', '-n', $args{name}, $self->{vg}->get_name() . '/' . $self->{name});

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return $newlv;
}

1;
