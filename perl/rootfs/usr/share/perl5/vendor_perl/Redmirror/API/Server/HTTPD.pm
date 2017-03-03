#!/usr/bin/perl

# This class instantiates HTTP::Daemon->new() from its local Package call to $class->new()
# but encapsulates the HTTP::Daemon object as $self->{_daemon} in a Redmirror::Object class.

package Redmirror::API::Server::HTTPD;
use parent 'Redmirror::API::Server';

use warnings;
use strict;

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
