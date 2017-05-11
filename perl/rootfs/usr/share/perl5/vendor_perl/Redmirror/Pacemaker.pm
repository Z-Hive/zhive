package Redmirror::Pacemaker;

use strict;
use warnings;

use Redmirror::Common;
use Redmirror::Exception;

use XML::LibXML::Simple;

sub pcs
{
	my ($class, @action) = @_;

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	my ($out, $err);
	popen3([ 'pcs', @action ], undef, \$out, \$err);

	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		$class->throw("Unable execute action '" . join(' ', @action) . "': $out: $err");
	}

	return $out;
}

sub location_info
{
	my $class = shift;

	my ($xml, $err);
	popen3([ qw(cibadmin --query --local --xpath //rsc_location) ], undef, \$xml, \$err);
	if (($? >> 8) != 0) {
		$class->throw("Unable to query CIB: $err");
	}

	$xml = XMLin($xml, ForceArray => [ 'rsc_location' ]);

	return _rsc_location_to_vm_host($xml->{rsc_location});
}

# Convert the per-id keyed hash coming from cibadmin to a $h->{vm}->{host}->{*} hashref
sub _rsc_location_to_vm_host
{
	my $rsc_locations = shift;

	my %ret;
	foreach my $c (keys %{ $rsc_locations }) {
		my $constraint = $rsc_locations->{$c};
		$ret{$constraint->{rsc}}->{$constraint->{node}} = {
			id		=> $c,
			score	=> $rsc_locations->{$c}->{score},
			node	=> $constraint->{node}
		};
	}

	return \%ret;
}

1;
__END__

=head1 NAME

Redmirror::Pacemaker::CIB - Stage bulk pcs actions to be commited together

=head1 SYNOPSIS

    use Redmirror::Pacemaker;

    $status = Redmirror::Pacemaker->pcs('status');

=head2 Methods

=over 4

=item Redmirror::Pacemaker->pcs(@action);

Execute pcs @action and return its stdout

=item $h = Redmirror::Pacemaker->location_info();

Returns the following hash:

$h->{vmname}->{nodename}->{ node => nodename, score => 100, id => constraint_id }

The above hash is populated for each location constraint.

=back
