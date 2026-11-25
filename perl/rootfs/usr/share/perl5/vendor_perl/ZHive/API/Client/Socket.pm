# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
#
# This file is part of ZHive.
#
# ZHive is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# ZHive is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with ZHive.  If not, see <http://www.gnu.org/licenses/>.

package ZHive::API::Client::Socket;
use parent 'ZHive::API';

use strict;
use warnings;

use ZHive::Config;

use IO::Socket::UNIX;

# Many of these functions start with underscores to stay out of the way of
# AUTOLOAD more than to indicate private methods. Still, these methods should
# really only be called by other descendants of ZHive::API::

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

	my $socket = ZHive::Config->paths->varrun() . "/api/$self->{host}.sock";
	if (! -S $socket) {
		$self->throw("$socket does not exist. Is zhive-apid running?");
	}

	my $sock = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Peer => $socket
	) or $self->throw("Couldn't establish connection to $socket: $!. Is zhive-apid running?");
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

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut
