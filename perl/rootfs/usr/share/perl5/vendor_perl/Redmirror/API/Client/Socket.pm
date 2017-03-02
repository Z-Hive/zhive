use strict;
use warnings;

package Redmirror::API::Client::Socket;
use parent 'Redmirror::API';

sub _class_vars
{
	my $self = shift;

	return { %{ $self->SUPER::_class_vars },
		sock	=> 'any_t', # Really this should be an object
	}
}

sub _dispatch
{
	my $self = shift;
	my $json = shift;

	my $ret;

	### Dispatch the request:
	my $fh = $self->{sock};
	print $fh "$json\n";
	$ret = <$fh>;
	chomp($ret);
	return $ret;
}

1;
