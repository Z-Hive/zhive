package Redmirror::API::Request;
use parent 'Redmirror::Object';

use Redmirror::Common qw/Debug/;
use Redmirror::API::Request::Part;

use Scalar::Util 'refaddr';
use Data::Dumper;
use JSON;

use strict;
use warnings;

sub _class_vars
{
	return { host => 'hostname_t' };
}

sub add
{
	my ($self, $o) = @_;

	return Redmirror::API::Request::Part->new(
			obj => $o,
			req => $self
		);
}

sub add_part
{
	my ($self, $part) = @_;

	$self->throw("Cannot add this part to a different request") if refaddr($part->{req}) != refaddr($self);

	$self->{_req_list} //= [];

	my $req_list = $self->{_req_list};
	my $idx = @$req_list;

	push @$req_list, $part;

	return $idx;
}

sub send
{
	my $self = shift;

	my $client = Redmirror::API::Client->new(host => $self->{host});

	my $resp = $client->_dispatch(to_json($self->_build_request(), { allow_blessed => 1, convert_blessed => 1 }));

	my $results = eval { from_json($resp) } || [];

	# This send() function is nearly duplicateing _deserialize() in API, so find a better way.
	# Also note that we are not evaluating exceptions, no are we caching objects that are being sent.
	my @ret;
	foreach my $result (@$results) {
		$self->throw("Server: " . Dumper($result->{exception})) if ($result->{exception});
		push @ret, $client->_instantiate_from_deserialized_hash($result->{retval});
	}

	return @ret;
}

sub _build_request
{
	my $self = shift;

	return [ map { { object => $_->{obj}, function => $_->{function}, args => $_->{args}, ret_idx_obj => $_->{ret_idx_obj} } } @{ $self->{_req_list} } ];
}

1;
