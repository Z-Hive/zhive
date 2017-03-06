package Redmirror::API::Client;

use strict;
use warnings;

use IO::Socket::UNIX;

use Redmirror::Common qw/throw/;
use Redmirror::API::Client::Socket;

# Maybe short circuit and return the object if host is localhost
sub new
{
	my ($class, %args) = @_;

	if (!defined($args{host})) {
		throw("host must be defined.");
	}

	my $socket = "/var/run/redmirror/api/$args{host}.sock";
	if (! -S $socket) {
		throw("$socket does not exist.");
	}

	my $sock = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Peer => $socket
	) or throw("Couldn't establish connection to $socket: $!");
	$sock->autoflush(1);

	my $api = Redmirror::API::Client::Socket->new(sock => $sock);
	$api->api_set_obj($args{obj}) if defined($args{obj});

	return $api;
}

1;
