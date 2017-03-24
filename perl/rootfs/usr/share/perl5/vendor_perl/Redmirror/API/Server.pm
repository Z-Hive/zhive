package Redmirror::API::Server;
use parent 'Redmirror::API';

use warnings;
use strict;

use JSON;

sub _do_api_call
{
	my $self = shift;
	my $json = shift;

	my $single_request = 0;
	my $request = from_json($json);

	# The original code sends single API requests, however this has been extended
	# such that multiple API requests can be run on the server if passed as an array.
	# Since the return convention is different, set $single_request appropriately.
	if (ref($request) eq 'HASH') {
		$request = [ $request ];
		$single_request = 1;
	}

	my @resp;
	foreach my $h (@{ $request }) {
		my $object;
		if (defined($h->{object})) {
			$object = $self->_instantiate_from_deserialized_hash($h->{object});
		}
		elsif (defined($h->{ret_idx_obj})) {
			$object = $resp[$h->{ret_idx_obj}]->{retval}->[0];
		}

		my $function = $h->{function};
		my $args = $self->_instantiate_from_deserialized_hash($h->{args});

		### Execute the request (RPC call):
		undef $@;

		my $return = eval {
			if (!defined($object)) {
				$self->throw("Object is undefined for request.");
			}
			[ $object->$function(@$args) ];
		};

		### Build and return response
		my $resp = {
				exception	=> $@,
				retval		=> $return
			};

		push @resp, $resp;

		last if $resp->{exception};
	}

	if ($single_request) {
		return to_json($resp[0], { convert_blessed => 1 });
	}
	else {
		return to_json(\@resp, { convert_blessed => 1 });
	}
}

1
