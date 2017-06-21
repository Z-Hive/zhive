package Redmirror::API::Client::Socket;
use parent 'Redmirror::API';

use strict;
use warnings;

use IO::Socket::UNIX;

# Many of these functions start with underscores to stay out of the way of
# AUTOLOAD more than to indicate private methods. Still, these methods should
# really only be called by other descendants of Redmirror::API::

sub _class_vars
{
	my $self = shift;

	return { %{ $self->SUPER::_class_vars },
		host => 'hostname_t'
	}
}

sub _connect
{
	my $self = shift;

	if (defined($self->{_sock})) {
		return $self->{_sock};
	}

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

sub _get_fd
{
	my $self = shift;

	return $self->_connect;
}

sub _dispatch
{
	my $self = shift;
	my $json = shift;

	$self->_json_send($json);

	return $self->_json_receive();
}

sub _json_send
{
	my $self = shift;
	my $json = shift;

	my $fh = $self->_connect();

	### Dispatch the request:
	print $fh "$json\n";
}

sub _json_receive
{
	my $self = shift;

	my $fh = $self->{_sock};

	my $ret = <$fh>;
	if (! defined($ret)) {
		$self->throw("Unexpected end of socket connected to $self->{host}.");
	}
	else {
		chomp($ret);
	}

	return $ret;
}

# TODO: We might be able to reclaim socks and not reconnect by using
# a hostname mapped pool of sockets that are already open.
sub DESTROY
{
	my $self = shift;

	if (defined($self->{_sock})) {
		close($self->{_sock});
	}

	return $self->SUPER::DESTROY();
}

1;
__END__
