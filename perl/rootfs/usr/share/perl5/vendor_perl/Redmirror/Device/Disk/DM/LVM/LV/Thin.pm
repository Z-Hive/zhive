use strict;
use warnings;

=head1 Thin.pm
=cut

package Redmirror::Device::Disk::DM::LVM::LV::Thin;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use Redmirror::Common;
use Redmirror::Device::Disk;

use POSIX;
use File::Basename;

sub _class_vars_required
{
	return [ qw/name/ ];
}

sub snapshot
{
	my ($self, %args) = @_;

	my %default_flags = (
		# $self->getname() is last in the argument list since this is the default name.
		# Don't let it get overwritten.
		name				=> Redmirror::Device::Disk::_snapshot_name(%args, name => $self->get_name()),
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

sub get_name
{
	my $self = shift;

	my $name = basename($self->{dev});
	$name =~ s/-drbd//;

	return $name;
}

1;
