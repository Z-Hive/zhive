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

	if (ref($o) =~ /^Redmirror::API::Client/) {
		$o = $o->{_obj};
	}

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


	# Note that we are caching objects that are being sent.
	my $i = 0;
	foreach my $result (@$results) {
		$self->throw("Server: " . Dumper($result->{exception})) if ($result->{exception});
		my $ret = $client->_instantiate_from_deserialized_hash($result->{retval});
		$self->{_req_list}->[$i]->{_result} = $ret;
		$i++;
	}

	$self->{_req_list} = [];

	return $i;
}

sub result
{
	my ($self, $part) = @_;

	my $ret = $part->{calling_part}->{_result};

	return @$ret if wantarray;
	return $ret->[0];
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
			defined($_->{ret_idx_obj}) ? (ret_idx_obj => $_->{ret_idx_obj}) : (),
			function	=> $_->{function},
			args		=> $_->{args}
		 } } @{ $self->{_req_list} }
	];
}

1;
