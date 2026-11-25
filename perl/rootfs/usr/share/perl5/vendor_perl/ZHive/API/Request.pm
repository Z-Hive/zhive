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

package ZHive::API::Request;
use parent 'ZHive::Object';

use ZHive::API::Client;
use ZHive::API::Request::Part;
use ZHive::Exception;

use Scalar::Util 'refaddr';
use Data::Dumper;
use IO::Select;

use strict;
use warnings;

=pod

The request module is intended to provide parallelizable batch remote execution
of requests.

Usage:

my $req = ZHive::API::Request->new(host => 'remotehost.fqdn');
my $drbd_class = $req->add('ZHive::Device::Disk::DRBD');
my $drbd = $drbd_class->get_drbd_by_name('foo');
$drbd->up();

async_send_requests($req);

$drbd = $req->result($drbd);

The resulting DRBD object can be used directly, but it will be wrapped by
ZHive::API::Client so calls will by synchronous. If you would like to use
this again as an async object:

$drbd = $req->add($drbd);
$drbd->secondary();
$drbd->down();

async_send_requests($drbd);

The function async_send_requests() takes an array of requests, and those
requests may reside on different (or maybe the same) hosts. Each request will
be run under a select loop and results can come back asynchronously while they
exec in parallel within (remote) API worker instances.

The wire format is as follows:

[
	{
		# Options can be sent to the backend. Currently available options are
		# implemented and documented in ZHive::API::Server.
		%options,

		# Object cache: Each index represents an object that is used in the request
		# list and is referenced by an ID.
		objlist => [
			{_obj => ...}, ...
		],
		v => 1 # version
	},
	# Request list: The array of requests that will be sent to the API worker.
	{
		obj => 0,                       # index into the object cache above
		ret_obj_idx => undef,           # undefined if an object is passed
		function => 'get_drbd_by_name', # the function to call
		args => [ 'foo' ]               # the arguments passed to the function
	},
	{
		obj => undef,                   # undefined, use ret_obj_idx`
		ret_obj_idx => 0,               # use the return value of the 0th request as the object
		function => 'up',               # the function to call
		args => [ ]                     # the arguments passed to the function
	},
	...
]

After async_send_requests() is called, it adds the result of each request list
entry to the same request reference so that the Request::Part can reference the
result. This is used by $req->result($drbd) to retreive the result from the
request.

Internal note: The only value within the original request that will remain
valid is result in order to prevent hanging references and memory leakage for
things like array arguments and passed objects.
=cut

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(async_send_requests);
}

sub _class_vars
{
	return { host => 'hostname_t' };
}

sub new
{
	my ($class, %args) = @_;

	my $self = $class->SUPER::new(%args);

	$self->{req_serial} = 0;

	return $self;
}

sub add
{
	my ($self, $o) = @_;

	if (ref($o) =~ /^ZHive::API::Client/) {
		$o = $o->{_obj};
	}

	if (ref($o) =~ /^ZHive::API::Request::Part/) {
		# If this request part is a resultant object from a call that instantiated
		# it as part of the return list (i.e., It was not provided with an object
		# by the API::Request caller), then its object must be set to that of the
		# result to that call. If not, then keep its existing object.
		if (!defined($o->{obj}) && defined($o->{request_ref}->{_result})) {
			$o->{obj} = $o->{req}->result($o);
		}

		# If we are calling add to the same request and an object exists, then we can
		# update the serial and reuse the object in this request. If the object is not
		# defined, then we can only use the object if the serial is the same. In this
		# latter case, someone is calling request->add on a Request::Part that was
		# already added to the request so there is nothing to do but return that same
		# request part.
		if (refaddr($o->{req}) == refaddr($self)) {
			if (defined($o->{obj})) {
				$o->{req_serial} = $self->{req_serial};
				return $o;
			}
			elsif ($o->{req_serial} == $self->{req_serial}) {
				return $o;
			}
		}

		$self->throw("Cannot add a request part without a result") if ! defined($o->{obj});
	}

	return ZHive::API::Request::Part->new(
			obj => $o,
			req => $self,
			req_serial => $self->{req_serial}
		);
}

# Add the Request::Part to this request (a function call was made).
# Note that a copy of the part is placed on the request list so that the part
# may be reused multiple times.
sub add_part
{
	my ($self, $part) = @_;
	my $cloned_part = { };

	# Only keep the pieces that we absolutely need to palce into the req_list and
	# return as Request::Part::AUTOLOAD's request_ref that would be used in the
	# future to get a result.
	foreach my $key (qw/function args obj ret_obj_idx/) {
		$cloned_part->{$key} = $part->{$key} if defined $part->{$key};
	}

	# If you get these then make sure you are not using the same
	# request object after that request object has been used to issue
	# the request with async_send_request.
	$self->throw("Cannot add this part to a different request") if refaddr($part->{req}) != refaddr($self);
	$self->throw("Cannot add this part from an older request") if $self->{req_serial} != $part->{req_serial};

	$self->{_req_list} //= [];

	my $req_list = $self->{_req_list};
	$cloned_part->{idx} = @$req_list;

	push @$req_list, $cloned_part;

	return $cloned_part;
}

# Send multiple requests in parallel
sub async_send_requests
{
	my @requests = grep { defined($_) } @_;

	my %args;

	if (ref($requests[0]) eq 'HASH') {
		%args = %{ shift @requests };
	}

	if (!@requests) {
		return;
	}

	my $s = IO::Select->new();

	my %request_fds;
	my %request_apis;

	foreach my $req (@requests) {
		next unless defined $req;

		try {
			my $api = ZHive::API::Client->new(host => $req->{host});

			$api->_json_send($req->_build_json(%args));

			my $fd = $api->_get_fd();
			$s->add($fd);

			$request_fds{$fd} = $req;
			$request_apis{$fd} = $api;
		};
		catch {
			Warn("Failed to send JSON to $req->{host}");
			foreach my $req_ref (@{ $req->{_req_list} }) {
				$req_ref->{_result} = [undef];
				$req_ref->{_ignored_exception} = ZHive::Exception->new(
					message => "Failed to send API request to $req->{host}");
			}
			$req->{_req_list} = [];
			$req->{req_serial}++;
		};
	}

	my $timeout = $args{timeout} // 30;

	# Poll interval for checking per-connection idle timeouts. Shorter than
	# $timeout so we can react promptly without relying on a single select call.
	my $interval = ($timeout < 5) ? $timeout : 5;

	my %last_activity;
	my %timeout_strikes;
	my @results;

	# Initialize idle timers at the moment each request is sent.
	$last_activity{$_} = time() foreach keys %request_fds;

	while (keys %request_fds) {
		IO::Select->select($s, undef, undef, $interval);

		my @readers = $s->can_read(0);
		foreach my $fd (@readers) {
			my $req = $request_fds{$fd};
			my $api = $request_apis{$fd};
			my $json = $api->_json_receive();

			push(@results, { req => $req, api => $api, json => $json });

			delete $request_fds{$fd};
			delete $request_apis{$fd};
			delete $last_activity{$fd};
			delete $timeout_strikes{$fd};

			$s->remove($fd);
		}

		# After $timeout idle seconds, verify the API endpoint is still accepting
		# connections before declaring it unresponsive. A successful connection
		# means the server is alive but still processing; reset the idle timer
		# and keep waiting. Only silence from a non-connectable endpoint is a
		# true timeout. Three consecutive failed probes are required before
		# declaring timeout so that a single transient connect error does not
		# abort a request the remote side is still processing.
		my $now = time();
		foreach my $fd (keys %request_fds) {
			next if $now - $last_activity{$fd} < $timeout;

			my $req = $request_fds{$fd};

			my $api_alive = eval {
				ZHive::API::Client->new(host => $req->{host})->_get_fd();
				1;
			};
			$@ = '';

			if ($api_alive) {
				$last_activity{$fd} = $now;
				$timeout_strikes{$fd} = 0;
				next;
			}

			$timeout_strikes{$fd}++;
			next if $timeout_strikes{$fd} < 3;

			Warn("Timed out waiting for API response from $req->{host}");
			foreach my $req_ref (@{ $req->{_req_list} }) {
				$req_ref->{_result} = [undef];
				$req_ref->{_ignored_exception} = ZHive::Exception->new(
					message => "Timed out waiting for API response from $req->{host}");
			}
			$req->{_req_list} = [];
			$req->{req_serial}++;

			delete $request_fds{$fd};
			delete $request_apis{$fd};
			delete $last_activity{$fd};
			delete $timeout_strikes{$fd};
			$s->remove($fd);
		}
	}

	# We have to process the collected results after finishing the file descriptor work
	# so we don't leave any remote APIs with incomplete requests. Unfortunately this means
	# we have to buffer results in RAM, so fix this if it becomes a problem.
	my @exceptions;
	foreach my $result (@results) {
		my $e;
		try {
			$e = $result->{req}->_process_json($result->{api}, $result->{json});
		};
		catch {
			if (! $args{ignore_exceptions}) {
				throw($@);
			}

			push(@exceptions, $@);
		};

		push(@exceptions, $e) if $e;
		delete($result->{json});
	}

	if (@exceptions) {
		if (@exceptions == 1) {
			if (ref($exceptions[0])) {
				$exceptions[0]->throw();
			}
			else {
				throw($exceptions[0]);
			}
		}
		else {
			throw(@exceptions . " exception(s) received while processing requests ^",
				exception_list => \@exceptions
			);
		}
	}
}

sub result
{
	my ($class, $part) = @_;

	if (! $part) {
		throw("ZHive::API::Request::Part not supplied");
	}

	if (! exists($part->{request_ref}->{_result})) {
		$part->throw("Request has no result! Did you call async_send_requests?");
	}

	my $ret = $part->{request_ref}->{_result};

	return @$ret if wantarray;
	$part->throw("!wantarray, but result has more than one element.") if @$ret > 1;
	return $ret->[0];
}

sub result_ignored_exception
{
	my ($class, $part) = @_;

	# This is not a typo, we check _result to make sure that it exists so that
	# we know the result was issued. If it does not exist, then someone has a
	# bug.
	if (!exists($part->{request_ref}->{_result})) {
		$part->throw("Request has no result! Did you call async_send_requests?");
	}

	# Return the exception which will be undef if none.
	return $part->{request_ref}->{_ignored_exception};
}

sub has_result
{
	my ($self, $part) = @_;

	return defined($part->{request_ref}) && exists($part->{request_ref}->{_result});
}

# Traverse the results and update the request references with those results.
sub _process_json
{
	require JSON;

	my ($self, $client, $json) = @_;

	my $results = eval { JSON::from_json($json) } || [];

	if (ref($results) ne 'ARRAY') {
		warn "Request.pm _process_json: expected ARRAY from JSON, got " . ref($results) . "; json=" . substr($json // '(undef)', 0, 200);
	}

	# _do_api_call returns a hash (not array) for single-request format requests.
	# Wrap it so the loop below works uniformly for both response formats.
	$results = [$results] if ref($results) eq 'HASH';

	my $e;
	my $i = 0;
	foreach my $result (@$results) {
		$e = $client->_get_result_exception($result);
		last if $e;

		my $ret = $client->_instantiate_from_deserialized_hash($result->{retval});
		my $req_ref = $self->{_req_list}->[$i];
		$req_ref->{_result} = $ret;

		my $ignored_exception = $client->_get_result_ignored_exception($result);
		$req_ref->{_ignored_exception} = $ignored_exception if (defined($ignored_exception));

		delete($req_ref->{args});
		delete($req_ref->{function});
		delete($req_ref->{obj});

		$i++;
	}

	# Any parts not covered by the response (truncated reply, empty JSON, or
	# early exit on error) receive a undef result so that result() returns undef
	# instead of throwing "Request has no result!".
	for my $j ($i .. $#{ $self->{_req_list} }) {
		$self->{_req_list}->[$j]->{_result} //= [undef];
	}

	# Clear the request list and increment the serial to prevent the old request parts
	# from being added to a new request.
	$self->{_req_list} = [];
	$self->{req_serial}++;

	return $e;
}

sub _build_json
{
	require JSON;

	my ($self, @args) = @_;

	return JSON::to_json($self->_build_request(@args), { allow_blessed => 1, convert_blessed => 1 });
}

sub _build_request
{
	my ($self, @args) = @_;

	my %objects;
	my @objects;

	# Build the object cache and replace the $req->{obj} with the index into the object cache.
	foreach my $req (@{ $self->{_req_list} }) {
		my $o = $req->{obj};
		my $idx;
		if (defined($o)) {
			my $key = refaddr($o) // $o;
			if (! defined($objects{$key})) {
				$idx = @objects;
				$objects{$key} = $idx;
				push @objects, $o;
			}
			else {
				$idx = $objects{$key};
			}

			$req->{obj} = $idx;
		}
	}

	# Build the reference tree to be jsonified and sent down the wire.
	return [
		{
			%{ $self->{_options} // {} },
			@args,
			objlist => \@objects,
			v		=> 1
		},
		map { {
			defined($_->{obj}) ? (object => $_->{obj}) : (),
			defined($_->{ret_obj_idx}) ? (ret_obj_idx => $_->{ret_obj_idx}) : (),
			function	=> $_->{function},
			args		=> $_->{args},
			trace		=> ZHive::Exception::_build_stack()
		 } } @{ $self->{_req_list} }
	];
}

sub options
{
	my ($self, %args) = @_;

	my %valid_options = (
		ignore_undef_objects => 1
	);

	foreach my $key (keys %args) {
		if (!defined($valid_options{$key})) {
			$self->throw("Invalid option $key");
		}

		$self->{_options}->{$key} = $args{$key};
	}

	return { %{ $self->{_options} } };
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
