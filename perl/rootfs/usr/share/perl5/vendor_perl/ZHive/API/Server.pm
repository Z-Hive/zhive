# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
#
# This file is part of ZHive.
#
# ZHive is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# ZHive is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with ZHive.  If not, see <http://www.gnu.org/licenses/>.

package ZHive::API::Server;
use parent 'ZHive::API';

use warnings;
use strict;

use Data::Dumper;
use Sys::Hostname;

sub _do_api_call
{
	require JSON;

	my $self = shift;
	my $json = shift;

	my $single_request = 0;
	my $request = JSON::from_json($json);

	my $object_list;
	my $request_options;
	my @resp;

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
		# Prevent the for loop from processing requests, but return the response exception:
		$resp[0] = { exception => ZHive::Exception->new(message => "Invalid request type: " . ref($request)) };
		$request = [];
	}

	for (my $i = 0; $i < scalar(@$request); $i++) {
		my $req = $request->[$i];
		my $resp = $resp[$i] = {};
		my $object;

		# Use the reference from the $object_list if it exists otherwise instantiate.
		if (defined($req->{object})) {
			if ($object_list) {
				$object = $object_list->[$req->{object}];
			}
			else {
				$object = $self->_instantiate_from_deserialized_hash($req->{object});
			}
		}
		elsif (defined($req->{ret_obj_idx})) {
			my $retval = $resp[$req->{ret_obj_idx}]->{retval};
			if (@$retval == 1) {
				# If ret_obj_idx is defined, then the object is being called from the
				# return value from something ealier in the request:
				$object = $retval->[0];
			}
			else {
				my $orig_request = $request->[$req->{ret_obj_idx}];
				my $e = ZHive::Exception->new(message => "(ret_obj_idx=$req->{ret_obj_idx}) as returned by $orig_request->{function}() is an array with " . scalar(@$retval) . " elements, cannot use it as a returned object.", data => [ $orig_request, $retval, $req ]);
				$resp->{exception} = $e;
				last;
			}
		}

		if (! defined($object)) {
			my $e = ZHive::Exception->new(message => "Object is undefined for request undef->$req->{function}()");
			if ($request_options->{ignore_undef_objects}) {
				$resp->{ignored_exception} = $e;
				next;
			}
			else {
				$resp->{exception} = $e;
				last;
			}
		}

		# Set up the variables used in the call and response:
		my $function = $req->{function};
		my $args = $self->_instantiate_from_deserialized_hash($req->{args});
		my $exception;
		my $ignored_exception;
		my $retval;

		### Execute the request (RPC call):
		$@ = '';

		my $class = ref($object) ? ref($object) : $object;

		my $start = time();
		print STDERR "==START== [" . hostname() . "] $class -> $function\n";

		$retval = eval { [ $object->$function(@$args) ]; };
		$exception = $@;

		if ($exception && $request_options->{ignore_exceptions}) {
			$ignored_exception = $exception;
			undef $exception;
			$retval = [];
		}

		# Clear any exception that was caught earlier so that the caller of _do_api_call 
		# doesn't think there was an exception. If it did throw above, then it will catch
		# that exception.
		$@ = '';

		my $elapsed = time() - $start;
		print STDERR "==DONE=== [" . hostname() . "($elapsed)] $class -> $function\n";

		### Build and return response
		$resp->{retval}            = $retval            if defined($retval);
		$resp->{exception}         = $exception         if (defined($exception) && (ref($exception) || $exception ne ''));
		$resp->{ignored_exception} = $ignored_exception if defined($ignored_exception);
		# Return the object in case it was modified by the function call
		$resp->{obj} = $object;
		last if exists $resp->{exception};
	}

	if ($single_request) {
		return JSON::to_json($resp[0], { convert_blessed => 1 });
	}
	else {
		# This could be a single request in the multi-request format.
		return JSON::to_json(\@resp, { convert_blessed => 1 });
	}
}

1;
__END__

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut
