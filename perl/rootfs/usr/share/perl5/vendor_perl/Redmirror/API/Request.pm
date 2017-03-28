package Redmirror::API::Request;
use parent 'Redmirror::Object';

use Redmirror::Common qw/Debug/;
use Redmirror::API::Request::Part;

use Scalar::Util 'refaddr';
use Data::Dumper;
use IO::Select;
use JSON;

use strict;
use warnings;

=pod
The request module is intended to provide parallelizable batch remote execution
of requests.

Usage: 

my $req = Redmirror::API::Request->new(host => 'remotehost.fqdn');
my $drbd_class = $req->add('Redmirror::Device::Disk::DRBD');
my $drbd = $drbd_class->get_drbd_by_name('foo');
$drbd->up();

async_send_requests($req);

$drbd = $req->result($drbd);

The resulting DRBD object can be used directly, but it will be wrapped by
Redmirror::API::Client so calls will by synchronous. If you would like to use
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
	# Object cache: Each index represents an object that is used in the request
	# list and is referenced by an ID.
	[
		{_obj => ...}, ...
	],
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

	if (ref($o) =~ /^Redmirror::API::Client/) {
		$o = $o->{_obj};
	}

	if (ref($o) =~ /^Redmirror::API::Request::Part/) {

		$o->{obj} = $o->{req}->result($o);

		if (refaddr($o->{req}) == refaddr($self)) {
			$o->{req_serial} = $self->{req_serial};
			return $o;
		}

		$self->throw("Cannot add a request part without a result") if ! defined($o->{obj});
	}

	return Redmirror::API::Request::Part->new(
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
	my $cloned_part = { %$part };

	$self->throw("Cannot add this part to a different request") if refaddr($part->{req}) != refaddr($self);
	$self->throw("Cannot add this part from an older request") if $self->{req_serial} != $part->{req_serial};

	$self->{_req_list} //= [];

	my $req_list = $self->{_req_list};
	$cloned_part->{idx} = @$req_list;

	push @$req_list, $cloned_part;

	return $cloned_part;
}

sub send
{
	my $self = shift;

	my $client = Redmirror::API::Client->new(host => $self->{host});

	my $resp = $client->_dispatch($self->_build_json());

	return $self->_process_json($client, $resp);
}

sub async_send_requests
{
	my @requests = @_;

	my $s = IO::Select->new();

	my %request_fds;
	my %request_apis;

	foreach my $req (@requests) {
		next unless defined $req;

		my $api = Redmirror::API::Client->new(host => $req->{host});

		$api->_json_send($req->_build_json());

		my $fd = $api->_get_fd();
		$s->add($fd);

		$request_fds{$fd} = $req;
		$request_apis{$fd} = $api;
	}

	do {
		IO::Select->select($s, undef, undef, undef);
		my @readers = $s->can_read(0);
		foreach my $fd (@readers) {
			my $req = $request_fds{$fd};
			my $api = $request_apis{$fd};
			my $json = $api->_json_receive();

			$req->_process_json($api, $json);

			delete $request_fds{$fd};
			delete $request_apis{$fd};

			$s->remove($fd);
		}
	} while (keys %request_fds);
}

sub result
{
	my ($self, $part) = @_;

	my $ret = $part->{request_ref}->{_result};

	return @$ret if wantarray;
	return $ret->[0];
}

# Traverse the results and update the request references with those results.
sub _process_json
{
	my ($self, $client, $json) = @_;

	my $results = eval { from_json($json) } || [];

	my $i = 0;
	foreach my $result (@$results) {
		$self->throw("Server: " . Dumper($result->{exception})) if ($result->{exception});
		my $ret = $client->_instantiate_from_deserialized_hash($result->{retval});
		my $req_ref = $self->{_req_list}->[$i];
		$req_ref->{_result} = $ret;

		delete($req_ref->{args});
		delete($req_ref->{function});
		delete($req_ref->{obj});

		$i++;
	}

	# Clear the request list and increment the serial to prevent the old request parts
	# from being added to a new request.
	$self->{_req_list} = [];
	$self->{req_serial}++;

	return $i;
}

sub _build_json
{
	my $self = shift;

	return to_json($self->_build_request(), { allow_blessed => 1, convert_blessed => 1 });
}

sub _build_request
{
	my $self = shift;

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
	return [ \@objects, 
		map { {
			defined($_->{obj}) ? (object => $_->{obj}) : (),
			defined($_->{ret_obj_idx}) ? (ret_obj_idx => $_->{ret_obj_idx}) : (),
			function	=> $_->{function},
			args		=> $_->{args}
		 } } @{ $self->{_req_list} }
	];
}

1;
