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

package ZHive::VM::State;

use strict;
use warnings;

use Fcntl qw(:flock);
use ZHive::Common qw(zhive_open zhive_mkdir);
use ZHive::Exception;

# Per-VM JSON state files for event timestamps used by vm-top.
# Stored under shared storage alongside other shared ZHive state.
use constant STATE_DIR => '/var/lib/zhive/shared/vm-state/';

################################################################################
### Class Methods ##############################################################
################################################################################

## write
## Record a timestamp for a lifecycle event field in a VM's state file.
## Acquires an exclusive lock on the VM's lock file before updating the JSON.
sub write
{
	require JSON;

	my ($class, %args) = @_;

	my $vm    = $args{vm}    or throw("ZHive::VM::State::write: 'vm' is required");
	my $field = $args{field} or throw("ZHive::VM::State::write: 'field' is required");
	my $time  = defined($args{time}) ? $args{time} : time();

	_ensure_dir();

	my $lock_file  = _lock_file($vm);
	my $state_file = _state_file($vm);

	my $lock_fh = zhive_open('>>', $lock_file);
	flock($lock_fh, LOCK_EX)
		or throw("ZHive::VM::State: Cannot lock $lock_file: $!");

	my $state = {};
	if (-f $state_file) {
		if (open(my $fh, '<', $state_file)) {
			local $/;
			my $json = <$fh>;
			close($fh);
			eval { $state = JSON::from_json($json) };
		}
	}

	$state->{$field} = $time;

	# Write atomically: write to temp file in same directory, then rename.
	my $tmp = "$state_file.tmp";
	my $fh = zhive_open('>', $tmp);
	print $fh JSON::to_json($state, { pretty => 1 });
	close($fh);
	rename($tmp, $state_file)
		or throw("ZHive::VM::State: Cannot rename $tmp to $state_file: $!");

	flock($lock_fh, LOCK_UN);
	close($lock_fh);

	return 1;
}

## read
## Return a hashref of all event timestamps for a VM.
## Acquires a shared lock so reads never see a partial write.
## Returns an empty hashref if the state file does not yet exist.
sub read
{
	require JSON;

	my ($class, %args) = @_;

	my $vm = $args{vm} or throw("ZHive::VM::State::read: 'vm' is required");

	my $lock_file  = _lock_file($vm);
	my $state_file = _state_file($vm);

	return {} unless -f $state_file;

	open(my $lock_fh, '>>', $lock_file)
		or throw("ZHive::VM::State: Cannot open lock file $lock_file: $!");
	flock($lock_fh, LOCK_SH)
		or throw("ZHive::VM::State: Cannot shared-lock $lock_file: $!");

	my $state = {};
	if (open(my $fh, '<', $state_file)) {
		local $/;
		my $json = <$fh>;
		close($fh);
		eval { $state = JSON::from_json($json) };
	}

	flock($lock_fh, LOCK_UN);
	close($lock_fh);

	return $state;
}

################################################################################
### Internal ###################################################################
################################################################################

sub _state_file { return STATE_DIR . $_[0] . '.json' }
sub _lock_file  { return STATE_DIR . $_[0] . '.lock' }

sub _ensure_dir
{
	my $dir = STATE_DIR;
	return if -d $dir;

	zhive_mkdir($dir);
}

1;
__END__

=head1 NAME

ZHive::VM::State - Per-VM lifecycle event timestamps for vm-top


=head1 SYNOPSIS

    use ZHive::VM::State;

    ZHive::VM::State->write(vm => 'myvm', field => 'last_started');
    my $state = ZHive::VM::State->read(vm => 'myvm');
    # $state->{last_started}  => epoch
    # $state->{last_stopped}  => epoch
    # etc.


=head1 DESCRIPTION

Maintains a per-VM JSON file under F</var/lib/zhive/shared/vm-state/> recording
Unix timestamps for VM lifecycle events. Each write is protected by an exclusive
flock; reads use a shared flock so concurrent readers never observe a partial
write.

The OCF agent (vm-drbd) writes timestamps on start, stop, migrate_to, and
migrate_from. L<vm-top(8)> reads them for display.


=head1 STATE DIRECTORY

F</var/lib/zhive/shared/vm-state/>

One F<E<lt>vmnameE<gt>.json> and one F<E<lt>vmnameE<gt>.lock> per VM.


=head1 METHODS

=over 4

=item ZHive::VM::State->write(vm => I<$name>, field => I<$field>[, time => I<$epoch>]);

Update I<$field> in the state file for I<$name> to I<$epoch>. If I<time> is
omitted, the current time is used. Creates the state directory and file if
absent. Throws on I/O failure.

Valid fields: C<last_started>, C<last_stopped>, C<last_migrated_in>,
C<last_migrated_out>.

=item my $state = ZHive::VM::State->read(vm => I<$name>);

Return a hashref of all stored timestamps for I<$name>. Returns C<{}> if the
state file does not exist. Throws on lock failure.

=back


=head1 SEE ALSO

L<vm-top(8)>, L<ZHive(3)>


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
