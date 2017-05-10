package Redmirror::Pacemaker;

use strict;
use warnings;

use Redmirror::Common;
use Redmirror::Exception;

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

=back
