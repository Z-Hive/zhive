package Redmirror::API::Request::Part;
use parent 'Redmirror::Object';

use strict;
use warnings;

use JSON;

our $AUTOLOAD;

sub _class_vars
{
	return {
		obj				=> 'redmirror_t',
		req				=> 'Redmirror::API::Request',
		idx				=> 'int_t',
		ret_idx_obj		=> 'int_t',
		function		=> 'name_t',
		args			=> 'ARRAY',
		calling_part	=> 'Redmirror::API::Request::Part'
	};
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

	$self->{idx} = $self->{req}->add_part($self);
	$self->{function} = $function;
	$self->{args} = \@_;

	my $part = Redmirror::API::Request::Part->new(
			ret_idx_obj		=> $self->{idx},
			req				=> $self->{req},
			calling_part	=> $self
		);

	return $part;
}

sub DESTROY { }

1;
