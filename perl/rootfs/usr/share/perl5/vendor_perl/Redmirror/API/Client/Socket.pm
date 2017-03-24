package Redmirror::API::Client::Socket;
use parent 'Redmirror::API';

use strict;
use warnings;

use IO::Socket::UNIX;

sub _class_vars
{
	my $self = shift;

	return { %{ $self->SUPER::_class_vars },
		host => 'hostname_t',
	}
}

sub _connect
{
	my $self = shift;

	my $socket = "/var/run/redmirror/api/$self->{host}.sock";
	if (! -S $socket) {
		$self->throw("$socket does not exist.");
	}

	my $sock = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Peer => $socket
	) or $self->throw("Couldn't establish connection to $socket: $!");
	$sock->autoflush(1);

	$self->{_sock} = $sock;

	return $sock;
}

sub _dispatch
{
	my $self = shift;
	my $json = shift;

	my $ret;

	my $fh = $self->{sock};

	if (!defined($fh)) {
		$fh = $self->_connect();
	}

	### Dispatch the request:
	print $fh "$json\n";
	$ret = <$fh>;
	chomp($ret);
	return $ret;
}

1;
