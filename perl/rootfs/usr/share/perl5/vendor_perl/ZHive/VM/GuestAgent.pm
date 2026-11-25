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

package ZHive::VM::GuestAgent;

use strict;
use warnings;

use IO::Select;
use IO::Socket::UNIX;
use ZHive::Config;
use ZHive::Exception;

use constant CHANNEL_NAME	=> 'org.zhive.guest.0';

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	return bless { vm_name => $args{vm_name}, _seq => 0 }, $class;
}

################################################################################
### Public Methods #############################################################
################################################################################

=head2 freeze

Send a freeze command to the guest agent.  Returns 1 if the agent acknowledged
the command, 0 if the agent socket is absent (agent not installed) or does not
respond within the configured timeout.  The socket is kept open for the
subsequent C<thaw> call.

=cut

sub freeze
{
	my ($self, %args) = @_;

	require JSON;

	my $freeze_id = sprintf('%08x%04x%04x', time(), $$ & 0xffff, $self->{_seq}++ & 0xffff);

	# Retry budget for LockConflict: the guest's safety timeout releases any
	# held lock within 10 seconds, so 15 seconds is sufficient headroom.
	my $deadline = time() + 15;

	while (1) {
		my $sock = $self->_connect() or return 0;

		my $cmd = JSON::to_json({
			execute		=> 'freeze',
			arguments	=> {
				mysql		=> $args{mysql} ? JSON::true() : JSON::false(),
				'freeze-id'	=> $freeze_id,
			},
		}) . "\n";

		print $sock $cmd or do {
			Warn($self->{vm_name} . ": guest agent write failed during freeze");
			$sock->close();
			return 0;
		};

		my $timeout = ZHive::Config->guest->freeze_timeout();
		my $sel = IO::Select->new($sock);

		if (!$sel->can_read($timeout)) {
			Warn($self->{vm_name} . ": guest agent freeze timed out after ${timeout}s");
			$sock->close();
			return 0;
		}

		my $resp = <$sock>;
		if (!defined($resp)) {
			Warn($self->{vm_name} . ": guest agent closed connection during freeze");
			$sock->close();
			return 0;
		}

		my $decoded = eval { JSON::from_json($resp) };
		if ($@) {
			Warn($self->{vm_name} . ": guest agent returned invalid JSON during freeze: $resp");
			$sock->close();
			return 0;
		}

		if (exists($decoded->{error})) {
			$sock->close();
			if ($decoded->{error}{class} eq 'LockConflict' && time() < $deadline) {
				sleep(1);
				next;
			}
			Warn($self->{vm_name} . ": guest agent freeze error: " . $decoded->{error}->{desc});
			return 0;
		}

		# Keep socket open so thaw can reuse the same connection.
		$self->{_sock}      = $sock;
		$self->{_freeze_id} = $freeze_id;
		return 1;
	}
}

=head2 thaw

Send a thaw command to the guest agent over the socket opened by C<freeze>.
Closes the socket regardless of outcome.

=cut

sub thaw
{
	my $self = shift;

	require JSON;

	my $sock      = $self->{_sock} or return;
	my $freeze_id = $self->{_freeze_id};
	delete $self->{_sock};
	delete $self->{_freeze_id};

	my $cmd = JSON::to_json({
		execute		=> 'thaw',
		arguments	=> { 'freeze-id' => $freeze_id },
	}) . "\n";

	print $sock $cmd or do {
		Warn($self->{vm_name} . ": guest agent write failed during thaw");
		$sock->close();
		return;
	};

	my $timeout = ZHive::Config->guest->freeze_timeout();
	my $sel = IO::Select->new($sock);
	$sel->can_read($timeout);

	$sock->close();
}

################################################################################
### Internal Methods ###########################################################
################################################################################

sub _socket_path
{
	my $self = shift;

	# libvirt >= 7.x: /run/libvirt/qemu/channel/<id>-<name>/<channel>
	# The numeric domain-id prefix requires a glob to locate.
	my ($new) = glob('/run/libvirt/qemu/channel/*-' . $self->{vm_name} . '/' . CHANNEL_NAME);
	return $new if defined($new) && -S $new;

	# libvirt < 7.x: /var/lib/libvirt/qemu/channel/target/<name>/<channel>
	my $old = '/var/lib/libvirt/qemu/channel/target/' . $self->{vm_name} . '/' . CHANNEL_NAME;
	return $old;
}

sub _connect
{
	my $self = shift;

	my $path = $self->_socket_path();

	return undef unless -S $path;

	my $sock = IO::Socket::UNIX->new(
		Type	=> SOCK_STREAM,
		Peer	=> $path,
	);

	if (!$sock) {
		Warn($self->{vm_name} . ": could not connect to guest agent socket: $!");
		return undef;
	}

	$sock->autoflush(1);
	return $sock;
}

1;

__END__

=head1 NAME

ZHive::VM::GuestAgent - Host-side client for the zhive-guest virtio-serial agent

=head1 SYNOPSIS

    use ZHive::VM::GuestAgent;

    my $agent = ZHive::VM::GuestAgent->new(vm_name => $vm->get_name());
    if ($agent->freeze(mysql => 1)) {
        # ... take disk snapshots ...
        $agent->thaw();
    }

=head2 Protocol

Commands and responses are newline-delimited JSON exchanged over the
virtio-serial channel C<org.zhive.guest.0>.  The host-side Unix socket is
at C</var/lib/libvirt/qemu/channel/target/E<lt>vm-nameE<gt>/org.zhive.guest.0>.

If the socket does not exist the VM either has no virtio-serial channel or the
zhive-guest service is not running.  C<freeze> returns 0 silently in that case
and no snapshot consistency guarantee is made.

=head2 Methods

=over 4

=item my $agent = ZHive::VM::GuestAgent->new(vm_name => $name);

Construct a guest agent handle for I<$name>.

=item my $ok = $agent->freeze(mysql => 0|1);

Send a freeze command.  When C<mysql> is true the guest agent acquires
C<FLUSH TABLES WITH READ LOCK> before syncing dirty buffers.  A unique
freeze-id is generated and included in the request; the guest uses it to
detect and reject overlapping freeze requests from different callers.
Returns 1 on success, 0 if the agent is absent, unresponsive, or returns
an error (snapshot proceeds without guest consistency).

=item $agent->thaw();

Release the freeze.  Sends the freeze-id from the preceding C<freeze> call
so the guest can verify the thaw matches the active lock.  Must be called
after a successful C<freeze> regardless of whether the snapshot succeeded.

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
