package Redmirror::API::Request::Part;
use parent 'Redmirror::Object';

use strict;
use warnings;

use JSON;

our $AUTOLOAD;

sub _class_vars
{
	return {
		obj			=> 'redmirror_t',
		req			=> 'Redmirror::API::Request',
		idx			=> 'int_t',
		ret_obj_idx	=> 'int_t',
		function	=> 'name_t',
		args		=> 'ARRAY',
		request_ref	=> 'HASH',
		req_serial	=> 'int_t'
	};
}

sub new
{
	my ($class, %args) = @_;

	if (ref($class)) {
		throw("You may not call new using an API request.");
	}

	return $class->SUPER::new(%args);
}

sub AUTOLOAD {
	our $depth;	BEGIN { $depth = 0; }

	$depth++;

	if ($depth > 100) {
		print STDERR "FATAL: Deep recursion calling $AUTOLOAD via AUTOLOAD.\n";
		exit 1;
	}

	my $self = shift;

	my $function = $AUTOLOAD;
	$function =~ s/.*:://;

	$self->{function} = $function;
	$self->{args} = \@_;
	my $cloned_part = $self->{req}->add_part($self);

	my $part = Redmirror::API::Request::Part->new(
			ret_obj_idx	=> $cloned_part->{idx},
			req			=> $self->{req},
			request_ref	=> $cloned_part,
			req_serial	=> $self->{req}->{req_serial}
		);

	# Delete these once they have been added since we don't need them.
	delete($self->{function});
	delete($self->{args});

	$depth--;

	return $part;
}

sub DESTROY { }

1;
__END__
