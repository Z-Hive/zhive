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

	$self->{_req_serial} = 0;

	return $self;
}

sub add
{
	my ($self, $o) = @_;

	if (ref($o) =~ /^Redmirror::API::Client/) {
		$o = $o->{_obj};
	}

	return Redmirror::API::Request::Part->new(
			obj => $o,
			req => $self,
			req_serial => $self->{_req_serial}
		);
}

sub add_part
{
	my ($self, $part) = @_;
	my $cloned_part = { %$part };

	$self->throw("Cannot add this part to a different request") if refaddr($part->{req}) != refaddr($self);
	$self->throw("Cannot add this part from an older request") if $self->{_req_serial} != $part->{req_serial};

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

sub _process_json
{
	my ($self, $client, $json) = @_;

	my $results = eval { from_json($json) } || [];

	my $i = 0;
	foreach my $result (@$results) {
		$self->throw("Server: " . Dumper($result->{exception})) if ($result->{exception});
		my $ret = $client->_instantiate_from_deserialized_hash($result->{retval});
		$self->{_req_list}->[$i]->{_result} = $ret;
		$i++;
	}

	$self->{_req_list} = [];
	$self->{_req_serial}++;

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
