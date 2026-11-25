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

package ZHive::Pacemaker::Events;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Config;
use ZHive::Exception;

use IO::Socket::UNIX;
use IO::Select;

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $self = $class->SUPER::new(%args);
	
	$self->_get_event_fd();

	return $self;
}

sub DESTROY
{
	my $self = shift;
	close($self->{_sock}) if (defined($self->{_sock}));
}

################################################################################
### Class Methods ##############################################################
################################################################################

# This method takes a list of filters that match the keys coming in from the alert socket.
# If any key matches any filter, it will return the event.
# TODO: Refactor this to support conjunctive so it only returns if all filters match any
# key in the filter list for each filter key:
# Example: alert_rsc => { demo1 => 1, test1 => 1 }
# This will return an event if alert_rsc matches either of demo1 or test1
sub waitfor
{
	require JSON;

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
			$event = JSON::from_json($event);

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

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _get_event_fd
{
	my $self = shift;

	if (defined($self->{_sock})) {
		return $self->{_sock};
	}

	my $socket = ZHive::Config->paths->varrun() . '/pcs-alertd/server.sock';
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

1;
__END__

=head1 NAME

ZHive::Pacemaker::Events - Manage Pacemaker events


=head1 SYNOPSIS

    use ZHive::Pacemaker::Events;

    my $events = ZHive::Pacemaker::Events->new();
    my $event = $events->waitfor(alert_rsc => { virtual_machine_1 }, alert_task => 'stop');


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $events = ZHive::Pacemaker::Events->new();

Creates a new Pacemaker events listener object and connects to the Pacemaker
alert socket to receive events. You must instantiate this object before any
Pacemaker operations that you will be waiting for, to avoid missing events in
a race condition.


=item my $event = $events->waitfor([I<$opts>, ]I<%args>);

Waits for an event given the specified arguments. As soon as any event
specified is found, this method returns the output from that event.

Options:

=over 4

=item B<timeout> I<timeout>

Specify how long (in seconds) to wait for an event.

=back

Arguments:

=over 4

=item B<alert_rsc> => { I<res1> => I<1>[, I<res2> => I<1>[, ...]] }

A map of the resources you wish to wait for events to happen to.

=item B<alert_task> I<regex>

A regular expression of events to wait for. For example,
(migrate_(to|from)|stop) will wait for either a migrate_to, migrate_from
or stop event to occur.

=back

=back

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
