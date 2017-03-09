use strict;
use warnings;

=head1 Thin.pm
=cut

package Redmirror::Device::Disk::DM::LVM::LV::Thin;
use parent 'Redmirror::Device::Disk::DM::LVM::LV';

use POSIX;

use Redmirror::Common;

sub _class_vars_required
{
	return [ qw/name/ ];
}

sub snapshot
{
	my $self = shift;
	my %args = @_;

	my $date = $args{date};
	$date //= strftime('%Y-%0m-%0d-%0H-%0M-%0S', localtime());
	delete $args{date};

	my $tag = $args{tag};
	$tag //= 'manual';
	delete $args{tag};

	my %default_flags = (
		name				=> "${date}_${tag}_$self->{name}", # Redmirror's snapshot name format
		setactivationskip	=> 'n',
		autobackup			=> 'n',
	);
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
