package Redmirror::Device::Disk::DM;
use parent 'Redmirror::Device::Disk';

use strict;
use warnings;

use Redmirror::Common qw/popen/;

sub get_table
{
	my $self = shift;

	my $table = popen(qw/dmsetup table/, $self->{path});
	chomp $table;

	return split(/\s+/, $table);
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM - Manage device mapper objects.


=head1 SYNOPSIS

    use Redmirror::Device::Disk;

    $disk = Redmirror::Device::Disk->detect($path);
    $table = $disk->get_table();


=head2 Parent

L<Redmirror::Device::Disk>


=head2 Methods

=over 4

=item my $table = $disk->get_table();

Returns the dmsetup table of $disk.

=back

See L<Redmirror::Device::Disk> for more available methods
