package Redmirror::API::Server;
use parent 'Redmirror::API';

use warnings;
use strict;

use JSON;
use Sys::Hostname;

sub _do_api_call
{
	my $self = shift;
	my $json = shift;

	my $single_request = 0;
	my $request = from_json($json);

	my $object_list;
	my $request_options;

	# The original code sends single API requests, however this has been extended
	# such that multiple API requests can be run on the server if passed as an array.
	# Since the return convention is different, set $single_request appropriately.
	if (ref($request) eq 'HASH') {
		$request = [ $request ];
		$single_request = 1;
	}
	elsif (ref($request) eq 'ARRAY') {
		# If this is an array, then the object list is the first element of the array.
		# instantiate them once for faster access and reduce network overhead.
		#
		# Available options:
		# ignore_undef_objects: If true, skip requests where $object is undef.
		#                       This might happen if an instantiating call returns
		#                       null and its subsequent call would reference an undef
		#                       object.
		$request_options = shift @$request;
		$object_list = $request_options->{objlist};
		$_ = $self->_instantiate_from_deserialized_hash($_) foreach @$object_list;
	}
	else {
		$self->throw("Invalid request type: " . ref($request));
	}

	my @resp;
	foreach my $h (@{ $request }) {
		my $object;

		# Use the reference from the $object_list if it exists otherwise instantiate.
		if (defined($h->{object})) {
			if ($object_list) {
				$object = $object_list->[$h->{object}];
			}
			else {
				$object = $self->_instantiate_from_deserialized_hash($h->{object});
			}
		}
		elsif (defined($h->{ret_obj_idx})) {
			my $retval = $resp[$h->{ret_obj_idx}]->{retval};	
			if (@$retval == 1) {
				# If ret_obj_idx is defined, then the object is being called from the
				# return value from something ealier in the request:
				$object = $retval->[0];
			}
			else {
				$self->throw("$h->{ret_obj_idx} is an array with more than one value, cannot use it as a referenced object.");
			}
		}

		# IMPORTANT! If you skip an iteration, be sure to push onto @resp.
		if (!defined($object) && $request_options->{ignore_undef_objects}) {
			push @resp, { retval => undef };
			next;
		}

		my $function = $h->{function};
		my $args = $self->_instantiate_from_deserialized_hash($h->{args});

		### Execute the request (RPC call):
		undef $@;

		print STDERR "==START== [" . hostname() . "] " . ref($object) . "->" . " $function\n";
		my $return = eval {
			if (!defined($object)) {
				$self->throw("Object is undefined for request undef->$function()");
			}
			[ $object->$function(@$args) ];
		};

		my $ignored_exception;
		if ($@ && $request_options->{ignore_exceptions}) {
			$ignored_exception = $@;
			undef $@;
			$return = [];
		}

		print STDERR "==DONE=== [" . hostname() . "] " . ref($object) . "->" . " $function\n";

		### Build and return response
		my $resp = {
				$@ ? (exception => $@) : (),
				defined($return) ? (retval => $return) : (),
				defined($ignored_exception) ? (ignored_exception => $ignored_exception) : ()
			};

		push @resp, $resp;

		last if exists $resp->{exception};
	}

	if ($single_request) {
		return to_json($resp[0], { convert_blessed => 1 });
	}
	else {
		return to_json(\@resp, { convert_blessed => 1 });
	}
}

1
