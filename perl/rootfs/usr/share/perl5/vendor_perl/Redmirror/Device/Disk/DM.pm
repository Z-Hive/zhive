use strict;
use warnings;

package Redmirror::Device::Disk::DM;
use parent 'Redmirror::Device::Disk';

use Redmirror::Common qw/popen throw/;

sub get_table
{
	my $self = shift;

	my $table = popen(qw/dmsetup table/, $self->{dev});
	chomp $table;

	return split(/\s+/, $table);
}

1;
