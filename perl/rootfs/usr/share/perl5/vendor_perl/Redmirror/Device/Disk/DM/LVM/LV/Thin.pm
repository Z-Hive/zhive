use strict;
use warnings;

=head1 Thin.pm
=cut

package Redmirror::Device::Disk::DM::LVM::LV::Thin;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use POSIX;

use Redmirror::Common;
use Redmirror::Device::Disk;

sub _class_vars_required
{
	return [ qw/name/ ];
}

sub snapshot
{
	my $self = shift;
	my %args = @_;

	my %default_flags = (
		name				=> Redmirror::Device::Disk::_snapshot_name(name => $self->{name}, %args),
		setactivationskip	=> 'n',
		autobackup			=> 'n',
	);

	# Remove these since they are not options that can be passed to lvcreate
	delete $args{date};
	delete $args{tag};

	my %flags = %default_flags;
	foreach my $key (keys %args) {
		$flags{$key} = $args{$key} if defined($args{$key});
	}

	my @flags = map { ( "--$_", $flags{$_} ) } keys %flags;

	my $txt;
	popen3([ 'lvcreate', @flags, '--snapshot', $self->{vg}->get_name() . '/' . $self->{name} ],
		undef,
		\$txt,
		\$txt);

	my $newlv = Redmirror::Device::Disk::DM::LVM::LV::Thin->new(name => $flags{name}, vg => $self->{vg});

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	return $newlv;
}

1;
