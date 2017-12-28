# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

package Redmirror::API::Client::Socket;
use parent 'Redmirror::API';

use strict;
use warnings;

use Redmirror::Config;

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

	my $socket = Redmirror::Config->paths->varrun() . "/api/$self->{host}.sock";
	if (! -S $socket) {
		$self->throw("$socket does not exist. Is this host a member of Pacemaker?");
	}

	my $sock = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Peer => $socket
	) or $self->throw("Couldn't establish connection to $socket: $!. Is this host a member of Pacemaker?");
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
		close(delete($self->{_sock}));
	}

	return $self->SUPER::DESTROY();
}

1;
__END__
