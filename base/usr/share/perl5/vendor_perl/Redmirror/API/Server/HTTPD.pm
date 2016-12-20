#!/usr/bin/perl

# This class instantiates HTTP::Daemon->new() from its local Package call to $class->new()
# but encapsulates the HTTP::Daemon object as $self->{_daemon} in a Redmirror::Object class.

use warnings;
use strict;

package Redmirror::API::Server::HTTPD;
use parent 'Redmirror::API';

use HTTP::Daemon;
use HTTP::Response;

use JSON;

use Redmirror::Common; # do not import throw()

sub _class_var_types
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_var_types },
		'HTTP::Daemon' => qr(^HTTP::Daemon$)
	}
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		_daemon => 'HTTP::Daemon'
	};
}

sub _do_api_call
{
	my $self = shift;
	my $json = shift;

	Debug('request: ', $json);
	#return "[]";

	my $h = from_json($json);
	my $object = $self->_instantiate_from_deserialized_hash($h->{object});
	my $function = $h->{function};
	my $args = $self->_instantiate_from_deserialized_hash($h->{args});

	### Execute the request (RPC call):
	Debug(ref($object). "->$function(args):", @$args);


	my $return;
	undef $@;
	eval {
		$return = [ $object->$function(@$args) ];
#		$self->throw('some exception');
	};
	my $exception = $@;
	Debug($exception);
	### Build and return response
	my $resp = to_json( {
			exception	=> $exception,
			retval		=> $return
		},
		{
			convert_blessed => 1
		}
	);

	Debug 'response: ', $resp;

	return $resp;
}

sub run
{
	my $self = shift;
	my %args = @_;

	my $d = $self->{_daemon} = HTTP::Daemon->new(ReuseAddr => 1, %args) || throw($@);

	while (my $c = $d->accept) {
		if (my $req = $c->get_request ) {
			$c->send_response($self->_do_api_call($req));
		}

		$c->close;
		undef $c;
	}
}

1;
