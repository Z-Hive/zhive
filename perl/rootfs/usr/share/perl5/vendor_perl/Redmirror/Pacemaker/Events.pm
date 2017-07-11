# Copyright (C) 2014-2017 eWheeler, Inc. <copyright@o.ewheeler.net>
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

package Redmirror::Pacemaker::Events;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Exception;

use IO::Socket::UNIX;
use IO::Select;
use JSON;

sub new
{
	my ($class, %args) = @_;

	my $self = $class->SUPER::new(%args);
	
	$self->_get_event_fd();

	return $self;
}

# This functions takes a list of filters that match the keys coming in from the alert socket.
# If any key matches any filter, it will return the event.
# TODO: Refactor this to support conjunctive so it only returns if all filters match any
# key in the filter list for each filter key:
# Example: alert_rsc => { demo1 => 1, test1 => 1 }
# This will return an event if alert_rsc matches either of demo1 or test1
sub waitfor
{
	my ($self, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}
	my %filter = @args;

	my $fd = $self->_get_event_fd();
	my $s = IO::Select->new();
	$s->add($fd);

	my $start_time = time();
	my $ret;
	while (1) {
		if ($opts->{timeout} && (time() - $start_time) >= $opts->{timeout}) {
			last;
		}

		if ($s->can_read(0)) {
			my $event = <$fd>;
			$event = from_json($event);

			my $to_match = scalar(keys(%filter));
			foreach my $k (keys(%filter)) {
				if (!defined($event->{$k})) {
					next;
				}

				if (ref($filter{$k}) eq 'HASH') {
					if ($filter{$k}->{$event->{$k}}) {
						$to_match--;
					}
				}
				elsif (!ref($filter{$k})) {
					if ($event->{$k} =~ m/^$filter{$k}$/) {
						$to_match--;
					}
				}
			}

			if ($to_match == 0) {
				$ret = $event;
				last;
			}
		}
		IO::Select::select($s, undef, undef, 1);
	}

	$s->remove($fd);
	close($fd);
	delete($self->{_sock});

	return $ret;
}

sub _get_event_fd
{
	my $self = shift;

	if (defined($self->{_sock})) {
		return $self->{_sock};
	}

	my $socket = "/var/run/redmirror/pcs-alertd/server.sock";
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

sub DESTROY
{
	my $self = shift;
	close($self->{_sock}) if (defined($self->{_sock}));
}

1;
__END__

=item my $events = Redmirror::Events->new();

Note that you must instantiate the object (connect) before any Pacemaker
operations that you will be waiting for so that they are not missed in
a race.
