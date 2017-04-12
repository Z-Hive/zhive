use strict;
use warnings;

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

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM::LV::Thin - Manage LVM Thin volumes


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM::LV::Thin;

    $lv = Redmirror::Device::Disk::DM::LVM::LV::Thin->new(name => $name, vg => $vg);

    $snapshot = $lv->snapshot(tag => 'hourly');


=head1 DESCRIPTION

Given a name and a volume group, a Thin object can be instantiated and actions
can be done on them. This package has methods specific to LVM Thin volumes in
it. Please see Redmirror::Device::Disk::DM::LVM::LV for more methods that can
be used with a Redmirror::Device::Disk::DM::LVM::LV::Thin object.


=head2 Methods

=over 4

=item my $lvsnap = $lvthin->snapshot(%args);

Create a snapshot of $lvthin. Allowed arguments are:

=over 4

=item date

Override the date. Format is C<YY-mm-dd-HH-MM-SS>

=item tag

The tag of the snapshot. Defaults to C<manual>

=item name

The name to give the snapshot. This option is mutually exclusive with date and name.

=item setactivationskip y|n

Flag LVM to skip activation of the snapshot

=back

See C<man lvcreate> for more options.

=back
