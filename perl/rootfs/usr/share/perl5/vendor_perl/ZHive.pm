# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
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

package ZHive;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Exception;
use ZHive::Common;
use ZHive::Config;
use ZHive::Corosync;
use ZHive::API::Request;
use ZHive::API::Client;
use ZHive::Date;
use ZHive::Device::Disk;
use ZHive::Device::Disk::DRBD;
use ZHive::Device::Disk::DM::LVM;
use ZHive::Device::Disk::DM::LVM::LV::Thinpool;
use ZHive::Device::Disk::ZVM::Thin;
use ZHive::Device::Disk::ZVM::ThinPool;
use ZHive::HV;
use ZHive::Lock;
use ZHive::Lock::Semaphore;
use ZHive::Pacemaker;
use ZHive::Pacemaker::CIB;
use ZHive::Pacemaker::Events;
use ZHive::VM;

use Sys::Virt;
use Sys::Hostname;
use File::Basename;

use constant drbd_pcs_cache => ZHive::Config->paths->cache() . '/drbd-pacemaker-mapping';

our $libvirt_connection;

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $self = bless(\%args, $class);

	return $self;
}


################################################################################
### Locking Methods ############################################################
################################################################################

sub semaphore_init
{
	my %static_semaphores = (
		cluster_edit => 1,
	);

	# Ignore errors and continue to initialize all semaphores even if
	# some are already initialized.
	foreach my $name (keys(%static_semaphores)) {
		my $sem = ZHive::Lock::Semaphore->new(name => $name);
		eval { $sem->init($static_semaphores{$name}) };
	}

	# Initialize configurable semaphores
	my $semaphores = ZHive::Config->semaphores();
	$semaphores = $semaphores->{config_hash};

	foreach my $name (keys(%$semaphores)) {
		my $sem = ZHive::Lock::Semaphore->new(name => $name);
		eval { $sem->init($semaphores->{$name}) };
	}
}


################################################################################
### Pool Methods ###############################################################
################################################################################

sub get_pools
{
	my ($self, $pool_name) = @_;

	my %args = (lv_layout => 'thin,pool');
	if (defined($pool_name)) {
		if ($pool_name =~ m!/!) {
			$args{lv_full_name} = $pool_name;
			$pool_name =~ s!^[^/]+/!!;
		}
		else {
			$args{lv_name} = $pool_name;
		}
	}

	my @pools = (
		ZHive::Device::Disk::DM::LVM->lv_list(%args),
		ZHive::Device::Disk::ZVM::ThinPool->get_pools($pool_name)
	);

	if (! @pools) {
		$self->throw("Failed to find any thinpool.");
	}

	return @pools;
}

sub get_pool
{
	my ($self, $pool_name) = @_;

	$pool_name //= ZHive::Config->lvm->pool_default;

	my @pools = $self->get_pools($pool_name);
	if (@pools > 1) {
		$self->throw("More than one pool found. You must pass \$pool_name or configure lvm:pool_default in /etc/zhive/zhive.conf", data => \@pools);
	}

	return $pools[0];
}


################################################################################
### Libvirt Methods ############################################################
################################################################################

sub libvirt
{
	my $reset = shift;

	my $uri = "qemu:///system";
	if (! defined($libvirt_connection)
			|| ! eval { $libvirt_connection->get_library_version() }
			|| $reset) {
		# This is necessary if we want to check $@ from a
		# Sys::Virt->new() failure since the eval above may have
		# set it.
		undef $@;

		$libvirt_connection = eval { Sys::Virt->new(uri => $uri) };
		if ($@) {
			throw("libvirt: Failed to get Sys::Virt object", data => $@);
		}
	}

	return $libvirt_connection;
}


################################################################################
### DRBD Methods ###############################################################
################################################################################

sub drbd_add
{
	my ($self, @drbds) = @_;

	my $opts = {};
	if (ref($drbds[0]) eq 'HASH') {
		$opts = shift(@drbds);
	}

	return () if !@drbds;

	if ($opts->{local_only} && $opts->{remote_host}) {
		$self->throw("You cannot specify remote_host with local_only.");
	}

	if (! $opts->{from_snapshot} && ! $opts->{size}) {
		$self->throw("Missing required argument size (or specify from_snapshot).");
	}

	my $local_host = hostname();
	my $remote_host = $opts->{remote_host};

	# Detect remote host if not specified.
	if (!defined($remote_host) && !$opts->{local_only}) {
		my @hvs = grep { $_->get_name() ne $local_host } $self->hv_list('@all');

		if (@hvs == 1) {
			$remote_host = $hvs[0]->get_name();
		}
		elsif (@hvs > 1) {
			$self->throw("You must specify remote => <host> or local-only => 1");
		}
	}

	my $req_local = ZHive::API::Request->new(host => $local_host);
	my $pool_local = $req_local->add($self)->get_pool($opts->{local_pool});

	my ($req_remote, $pool_remote);
	if ($remote_host) {
		$req_remote = ZHive::API::Request->new(host => $remote_host);
		$pool_remote = $req_remote->add($self)->get_pool($opts->{remote_pool});
	}

	foreach my $name (@drbds) {
		if (-e "/etc/drbd.d/$name.res") {
			$self->throw("$name: Resource file /etc/drbd.d/$name.res already exists.");
		}
	}

	my @drbd_reqs;
	my @drbd_devices;
	foreach my $orig_name (@drbds) {
		my $name = $orig_name;

		my ($ll_dev_local, $ll_dev_remote);
		my ($snapshot_local, $snapshot_remote);
		if ($opts->{from_snapshot}) {
			# If processing with from_snapshot, then $name takes the following format:
			# 	<date>_<tag>_<name>[:dest_name]
			# First we split out the snapshot from the
			# destination name if any. If the destination name
			# was not specified, then split out the date and
			# tag and rejoin on any underscores that might be
			# in the name since name can contain underscores.
			# For example:
			# 	2017-06-07_07-00-03_hourly_test-1_0 -> test-1_0
			my ($snapshot, $destname) = split(':', $name);
			if (! defined($destname)) {
				my ($date, $tag, $lvname) = ZHive::Device::Disk::_snapshot_name_parse($snapshot);
				$name = $lvname;
			}
			else {
				$name = $destname;
			}

			my $vg_local = $req_local->add($pool_local)->get_vg();
			$snapshot_local = $vg_local->get_lv_by_name($snapshot);
			$ll_dev_local = $snapshot_local->snapshot(name => $name);

			if ($remote_host) {
				my $vg_remote = $req_remote->add($pool_remote)->get_vg();
				$snapshot_remote = $vg_remote->get_lv_by_name($snapshot);
				$ll_dev_remote = $snapshot_remote->snapshot(name => $name);
			}

		}
		else {
			$ll_dev_local = $req_local->add($pool_local)->lvcreate(name => $name, size => $opts->{size});

			if ($remote_host) {
				$ll_dev_remote = $req_remote->add($pool_remote)->lvcreate(name => $name, size => $opts->{size});
			}
		}

		try {
			async_send_requests($req_local, $req_remote);
		};
		catch {
			if ($opts->{from_snapshot}) {
				if (! $req_local->has_result($snapshot_local) || ! defined($req_local->result($snapshot_local))) {
					$self->throw("Unable to find a logical volume on $local_host as snapshot origin $orig_name.");
				}
				if (! $req_local->has_result($ll_dev_local) || ! defined($req_local->result($ll_dev_local))) {
					$self->throw("Unable to snapshot $orig_name into $name");
				}

				if ($remote_host) {
					if (! $req_remote->has_result($snapshot_remote) || ! defined($req_remote->result($snapshot_remote))) {
						$self->throw("Unable to find a logical volume on $remote_host as snapshot origin $orig_name.");
					}
					if (! $req_remote->has_result($ll_dev_remote) || ! defined($req_remote->result($ll_dev_remote))) {
						$self->throw("Unable to snapshot $orig_name into $name");
					}
				}
			}
			$@->throw();
		};

		$ll_dev_local = $req_local->result($ll_dev_local);
		$ll_dev_remote = $req_remote->result($ll_dev_remote) if $remote_host;

		my $drbd = ZHive::Device::Disk::DRBD->add_res(
			name	=> $name,
			hosts	=> {
				$local_host => $ll_dev_local,
				$remote_host ? ($remote_host => $ll_dev_remote) : ()
			}
		);

		my $drbd_req_local = ZHive::API::Request->new(host => $local_host);
		my $drbd_req_remote;

		my $drbd_local = $drbd_req_local->add($drbd);

		$drbd_local->init() unless $opts->{from_snapshot};
		$drbd_local->up_noconnect();
		$drbd_local->disk_options('disk-flushes' => 'no', 'md-flushes' => 'no');

		if ($remote_host) {
			$drbd_req_remote = ZHive::API::Request->new(host => $remote_host);

			my $drbd_remote = $drbd_req_remote->add('ZHive::Device::Disk::DRBD')->get_drbd_by_name($name);

			$drbd_remote->init() unless $opts->{from_snapshot};
			$drbd_remote->up_noconnect();
			$drbd_remote->disk_options('disk-flushes' => 'no', 'md-flushes' => 'no');

			# Connect with minimal delay (.1s).
			$drbd_local->connect('ping-timeout' => 1);
			$drbd_remote->connect('ping-timeout' => 1);

			if ($opts->{from_snapshot}) {
				$drbd_local->waitfor(pdsk => 'UpToDate', disk => 'UpToDate', cstate => 'Connected');
				$drbd_remote->waitfor(pdsk => 'UpToDate', disk => 'UpToDate', cstate => 'Connected');
			}
			else {
				$drbd_local->waitfor(pdsk => 'Inconsistent', disk => 'Inconsistent', cstate => 'Connected');
				$drbd_remote->waitfor(pdsk => 'Inconsistent', disk => 'Inconsistent', cstate => 'Connected');
				$drbd_local->new_current_uuid();
			}

			# Revert any settings to those specified by the config.
			$drbd_remote->adjust();
		}
		else { # Local only
			# If we don't force primary, the following error message occurs:
			# "State change failed: (-2) Need access to UpToDate data"
			# Force primary and then secondary to avoid this error.
			$drbd_local->primary('force');
			$drbd_local->secondary();
		}

		$drbd_local->adjust();

		push @drbd_devices, $drbd;

		push @drbd_reqs, $drbd_req_local, $drbd_req_remote;
	}

	async_send_requests(@drbd_reqs);

	return @drbd_devices;
}

sub drbd_import
{
	my ($self, @drbd_names) = @_;

	my $opts = {};
	if (ref($drbd_names[0]) eq 'HASH') {
		$opts = shift(@drbd_names);
	}

	return if !@drbd_names;

	my $local_host = hostname();
	my $remote_host = $opts->{remote_host};

	if ($remote_host eq $local_host) {
		$self->throw("The remote host that you specified is the same as localhost. Choose a different remote host.");
	}

	# Detect remote host if not specified.
	if (!defined($remote_host)) {
		my @hvs = grep { $_->get_name() ne $local_host } $self->hv_list('@all');

		if (@hvs == 1) {
			$remote_host = $hvs[0]->get_name();
		}
		elsif (@hvs > 1) {
			$self->throw("Missing argument remote_host.");
		}
		else {
			$self->throw("No remote hypervisor detected!");
		}
	}

	my $pool_local = $self->get_pool($opts->{local_pool});
	my $vg_local = $pool_local->get_vg();
	my $req_remote = ZHive::API::Request->new(host => $remote_host);
	my $drbd_list = $req_remote->add($self)->drbd_list(@drbd_names);

	async_send_requests($req_remote);

	my %drbds_remote;
	foreach my $drbd ($req_remote->result($drbd_list)) {
		my $name = $drbd->get_name();
		$drbds_remote{$name}->{obj} = $drbd;
		$drbds_remote{$name}->{hosts} = $req_remote->add($drbd)->get_hosts();
	}

	async_send_requests($req_remote);

	if (!%drbds_remote) {
		$self->throw("Could not find specified DRBDs on $remote_host.");
	}

	my @drbd_reqs;
	foreach my $name (keys %drbds_remote) {
		# if $drbd exists, it is connected and it has $remote_host
		# as the peer node, then skip the import. This may not be
		# correct for DRBD 9 since connection states are per host.
		my $drbd = ZHive::Device::Disk::DRBD->get_drbd_by_name($name);
		if (defined($drbd) && $drbd->is_connected() && grep { $remote_host } $drbd->get_hosts()) {
			next;
		}

		my $ll_dev_local = ZHive::Device::Disk::DM::LVM->lv_list(lv_name => $name, vg_name => $vg_local->get_name());

		my $ll_dev_exists;
		if ($ll_dev_local) {
			$ll_dev_exists = 1;
		}

		# Down the old host's DRBD since we are the new peer of $remote_host.
		# This would need to be refactored to add ourself as a host for DRBD 9.
		my %req_old_hosts;
		foreach my $host ($req_remote->result($drbds_remote{$name}->{hosts})) {
			next if $host eq $local_host;
			next if $host eq $remote_host;

			$req_old_hosts{$host} //= ZHive::API::Request->new(host => $host);
			my $req_old = $req_old_hosts{$host};
			$req_old->options(ignore_undef_objects => 1);

			my $old_drbd = $req_old->add('ZHive::Device::Disk::DRBD')->get_drbd_by_name($name);
			$old_drbd->down();

			if ($ll_dev_exists) {
				$old_drbd->snapshot(snap_local => 1, tag => 'pivot-away');
			}
		}

		try {
			async_send_requests(values %req_old_hosts);
		};
		catch {
			$self->throw("Unable to down $name on tertiary host: " . $@->message());
		};

		my $drbd_remote = $req_remote->add($drbds_remote{$name}->{obj});

		$drbd_remote->disconnect();

		my $ll_dev_remote = $drbd_remote->get_ll_dev();
		my $size = $ll_dev_remote->getsize64();

		async_send_requests($req_remote);
		$size = $req_remote->result($size);

		if (! $ll_dev_exists) {
			$ll_dev_local = $pool_local->lvcreate(name => $name,
								size => "${size}B");
		}

		$drbd = ZHive::Device::Disk::DRBD->add_res(
			overwrite	=> 1,
			name		=> $name,
			hosts		=> {
				$local_host		=> $ll_dev_local,
				$remote_host	=> $req_remote->result($ll_dev_remote)
			}
		);

		if ($ll_dev_exists) {
			$drbd->down();
			$ll_dev_local->snapshot(tag => 'pivot-to');

			my $ll_dev_size = $ll_dev_local->getsize64();
			if ($ll_dev_size != $size) {
				$ll_dev_local->resize("${size}B");
			}
		}

		my $drbd_req_local = ZHive::API::Request->new(host => $local_host);
		my $drbd_req_remote = ZHive::API::Request->new(host => $remote_host);

		my $drbd_local = $drbd_req_local->add($drbd);
		$drbd_remote = $drbd_req_remote->add($drbds_remote{$name}->{obj});

		# Adjust also does a connect
		$drbd_remote->adjust();
		$drbd_remote->disconnect() if $opts->{no_peer_connect};

		$drbd_local->init();
		$drbd_local->up_noconnect();
		$drbd_local->connect() if $opts->{connect};

		push @drbd_reqs, $drbd_req_local, $drbd_req_remote;
	}

	async_send_requests(@drbd_reqs);

	return 1;
}

sub drbd_ll_dev_snapshot
{
	my ($self, @drbds) = @_;

	my $opts = {};
	if (ref($drbds[0]) eq 'HASH') {
		$opts = shift(@drbds);
	}

	return if !@drbds;

	if ($opts->{name} && @drbds > 1) {
		$self->throw("You cannot specify name unless you only pass a single DRBD.");
	}

	my $disconnect = $opts->{disconnect};
	my $no_reconnect = $opts->{no_reconnect};

	delete($opts->{disconnect});
	delete($opts->{no_reconnect});

	# If no_reconnect, assume disconnect
	$disconnect = $no_reconnect if $no_reconnect;

	foreach my $drbd (@drbds) {
		$drbd->disconnect() if $disconnect;
		$drbd->ll_dev_snapshot(%$opts);
		$drbd->connect() if $disconnect && !$no_reconnect;
	}
}

sub drbd_clone
{
	my ($self, @drbd_names) = @_;

	my $opts = {};
	if (ref($drbd_names[0]) eq 'HASH') {
		$opts = shift(@drbd_names);
	}

	# Disconect during snapshot for a cleaner clone resync.
	$opts->{disconnect} //= 1;
	$opts->{tag} //= 'clone';

	my $source = shift(@drbd_names);
	my $drbd = ZHive::Device::Disk::DRBD->get_drbd_by_name($source);
	$self->throw("No such DRBD volume $source.") if not $drbd;

	# If no destinations are passed, clone as date_tag_name
	if (!@drbd_names) {
		push @drbd_names, ZHive::Device::Disk::_snapshot_name(%$opts, name => $source);
	}

	my @drbds;
	my %reqs;
	foreach my $dest (@drbd_names) {
		my $clone = $drbd->clone(%$opts, name => $dest);

		foreach my $host ($clone->get_hosts()) {
			$reqs{$host} //= ZHive::API::Request->new(host => $host);

			my $req = $reqs{$host};
			my $clone_api = $req->add($clone);

			$clone_api->up_noconnect();
			if (!$opts->{snap_local}) {
				$clone_api->connect('ping-timeout' => 1);
				$clone_api->waitfor(cstate => 'Connected');
				$clone_api->adjust();
			}
		}
		push @drbds, $clone;
	}

	async_send_requests(values %reqs);

	return @drbds;
}

sub drbd_revert
{
	my ($self, @drbds) = @_;

	my $opts = {};
	if (ref($drbds[0]) eq 'HASH') {
		$opts = shift(@drbds);
	}

	return 0 if !@drbds;

	my %lv_list_opts = (
		tag		=> $opts->{tag},
		date	=> $opts->{date}
	);

	if (!defined($lv_list_opts{date})) {
		$self->throw("Missing required argument date");
	}

	if (!defined($lv_list_opts{tag})) {
		$self->throw("Missing required argument tag");
	}

	my $local_host = hostname();

	my $req_local = ZHive::API::Request->new(host => $local_host);
	my %req_remote;

	foreach my $drbd (@drbds) {
		my $name = $drbd->get_name();
		my $status = $drbd->status();

		# Unless the date is passed, we want the date as close to the moment of snapshot
		# as possible, so do it in the loop.
		my $backup_date = $opts->{backup_date} // ZHive::Date->new();
		my $backup_tag = $opts->{backup_tag} // 'reverted';

		if (! $opts->{local_only} && $status->{cstate} !~ /Connected|Sync[ST]|Verify[ST]/) {
			$self->throw("Cannot revert $name because it is not connected.");
		}

		if ($status->{role} eq 'Primary' || (! $opts->{local_only} && $status->{peer} eq 'Primary')) {
			$self->throw("Cannot revert $name because it is primary.");
		}

		# TODO: Somehow assert that $lv_local is defined before issuing the rename.
		my $lv_local = $req_local->add('ZHive::Device::Disk::DM::LVM')->lv_list(name => $name, %lv_list_opts);

		my $drbd_local = $req_local->add($drbd);
		my $ll_dev_local = $drbd_local->get_ll_dev();

		$drbd_local->down();

		$ll_dev_local->rename(date => $backup_date, tag => $backup_tag);
		$ll_dev_local->deactivate();

		$lv_local->snapshot(setactivationskip => 'n', name => $name);

		$drbd_local->up_noconnect();
		$drbd_local->connect();

		my ($remote_host, $ll_dev_remote, $lv_remote);
		if (! $opts->{local_only}) {
			$remote_host = $drbd->get_remote_hosts();
			$req_remote{$remote_host} //= ZHive::API::Request->new(host => $remote_host);

			my $drbd_remote = $req_remote{$remote_host}->add('ZHive::Device::Disk::DRBD')->get_drbd_by_name($name);
			$drbd_remote->down();

			$ll_dev_remote = $drbd_remote->get_ll_dev();
			$ll_dev_remote->rename(tag => $backup_tag, date => $backup_date);
			$ll_dev_remote->deactivate();

			$lv_remote = $req_remote{$remote_host}->add('ZHive::Device::Disk::DM::LVM')->lv_list(name => $name, %lv_list_opts);
			$lv_remote->snapshot(setactivationskip => 'n', name => $name);

			$drbd_remote->up_noconnect();
			$drbd_remote->connect();
		}

		# In theory, these could be collected and
		# fired off all at once. If this were to happen,
		# then error checking would require all of the
		# lv_local/lv_remote/ll_dev_local/ll_dev_remote variables
		# to be tracked per request in order to throw in a sane
		# way. For now this is more bookkeeping than we want to
		# do even though it might be faster.
		try {
			async_send_requests($req_local, values %req_remote);
		};
		catch {
			if (! $req_local->has_result($lv_local) || ! defined($req_local->result($lv_local))) {
				$self->throw("Unable to find a logical volume on $local_host to revert using name=$name, tag=$lv_list_opts{tag}, date=$lv_list_opts{date}.");
			}
			if (! $req_local->has_result($ll_dev_local) || ! defined($req_local->result($ll_dev_local))) {
				$self->throw("Unable to find lower level device for $name");
			}

			if (! $opts->{local_only}) {
				my $req_remote = $req_remote{$remote_host};
				if (! $req_remote->has_result($lv_remote) || ! defined($req_remote->result($lv_remote))) {
					$self->throw("Unable to find a logical volume on $remote_host to revert using name=$name, tag=$lv_list_opts{tag}, date=$lv_list_opts{date}.");
				}
				if (! $req_remote->has_result($ll_dev_remote) || ! defined($req_remote->result($ll_dev_remote))) {
					$self->throw("Unable to find lower level device for $name");
				}
			}

			$@->throw();
		};
	}

	return 1;
}

sub drbd_delete
{
	my ($self, @drbds) = @_;

	my $opts = {};
	if (ref($drbds[0]) eq 'HASH') {
		$opts = shift(@drbds);
	}

	return if !@drbds;

	foreach my $drbd (@drbds) {
		$drbd->delete(%$opts);
	}

	return 1;
}

sub drbd_get_vms
{
	my ($self, $drbd) = @_;

	my @vms = $self->_drbd_get_vms_from_cache($drbd);

	return @vms if @vms;

	my $lock = ZHive::Lock->new(file => '/var/lock/zhive_drbd_get_vms.lock');
	$lock->lock();

	if (! -e drbd_pcs_cache) {
		$self->_map_drbd_to_pcs();
	}

	@vms = $self->_drbd_get_vms_from_cache($drbd);

	if (@vms) {
		$lock->unlock();
		return @vms;
	}

	$self->_map_drbd_to_pcs();

	$lock->unlock();

	return $self->_drbd_get_vms_from_cache($drbd);
}


#TODO: Validate filter options. Note that dstate is reported as "disk/pdsk" by `drbdsetup dstate`.
#$VAR1 = {
#          'flags_susp' => '',
#          'pdsk' => 'UpToDate',
#          'disk' => 'UpToDate',
#          'volume' => '0',
#          'res_name' => 'foo',
#          'minor' => '7740',
#          'flags_aftr_isp' => '',
#          'resynced_percent' => '',
#          'flags_peer_isp' => '',
#          'sh_status_process' => undef,
#          'cstate' => 'Connected',
#          'peer' => 'Secondary',
#          'known' => 'Configured',
#          'role' => 'Secondary',
#          'flags_user_isp' => ''
#        };


# drbd_list validates options in args against the XML and state data structures.
# If you pass something as an arg that does not exist in the state nore xml
# structure, then it will return an empty list.
sub drbd_list
{
	my ($self, @list) = @_;

	my $opts = {};
	if (ref($list[0]) eq 'HASH') {
		$opts = shift(@list);
	}

	return () if !@list;

	my $xml = $self->_drbd_xml($opts->{cache});
	my $drbds = $self->_drbd_sh_status($opts->{cache});

	delete($opts->{cache});

	# Populate $xml->{$res}->{obj} as a hash ready for instantiation as a
	# ZHive::Device::Disk::DRBD object.
	foreach my $drbd_name (keys %{ $xml }) {
		my $drbd = $xml->{$drbd_name};
		my $obj = $drbd->{obj} = {};

		$obj->{name} = $drbd_name;
		$obj->{minor} = ZHive::Device::Disk::DRBD::_xml_get_minor($xml->{$drbd_name});
		$obj->{hosts} = [ keys($drbd->{host}) ];
	}

	# Return DRBDs by "%vmname"
	my @vm_drbd_names;
	my @vm_list = @list;
	my @vms = $self->vm_list({ connect => 1 }, grep { $_ =~ s/^%// } @vm_list);
	foreach my $vm (@vms) {
		my @drbds = $vm->get_drbd_disks();
		foreach my $drbd (@drbds) {
			push(@vm_drbd_names, $drbd->get_name());
		}
	}

	my @drbd_list = $self->_get_drbds(@list, @vm_drbd_names);

	# Combine information from `drbdadm dump-xml` with `drbdadm sh-status` so that
	# _drbd_list_match can filter using data from either.
	foreach my $drbd (@drbd_list) {
		foreach my $key (keys %{ $xml->{$drbd}->{obj} }) {
			$drbds->{$drbd}->{$key} = $xml->{$drbd}->{obj}->{$key};
		}
	}

	# Filter the list of DRBDs passed into the resulting list of resource names to
	# instantiate.
	my @drbds = grep { _drbd_list_match($opts, $drbds->{$_}) } @drbd_list;

	return map { ZHive::Device::Disk::DRBD->new( %{ $xml->{$_}->{obj} } ) } @drbds;
}

sub _drbd_list_match
{
	my ($opt, $drbd_info) = @_;

	return 0 unless defined($drbd_info);

	foreach my $key (keys %{ $opt }) {
		return 0 if (defined($opt->{$key}) && !defined($drbd_info->{$key}));

		if (defined($opt->{$key}) && defined($drbd_info->{$key})) {
			if ($opt->{$key} =~ /^\^(.+)$/) {
				return 0 if lc($1) eq lc($drbd_info->{$key});
			}
			else {
				return 0 if lc($opt->{$key}) ne lc($drbd_info->{$key});
			}
		}
	}

	return 1;
}

sub _get_drbds
{
	my ($self, @drbds) = @_;

	return $self->_group_buildlist(ZHive::Config->paths->groups() . '/drbd', $self->{_drbd_xml}, {}, @drbds);
}

sub _drbd_sh_status
{
	my $self = shift;
	my $cache = shift;

	if ($cache && defined($self->{_drbd_sh_status})) {
		return $self->{_drbd_sh_status};
	}

	$self->{_drbd_sh_status} = ZHive::Device::Disk::DRBD::sh_status();

	return $self->{_drbd_sh_status};
}

sub _drbd_xml
{
	my ($self, $cache) = @_;

	if ($cache && defined($self->{_drbd_xml})) {
		return $self->{_drbd_xml};
	}

	$self->{_drbd_xml} = ZHive::Device::Disk::DRBD::dump_xml_all();

	return $self->{_drbd_xml};
}

sub _drbd_get_vms_from_cache
{
	my ($self, $drbd) = @_;

	if (open(my $fh, '<', drbd_pcs_cache)) {
		my $drbd_name = $drbd->get_name();
		my @lines = grep { /:\Q$drbd_name\E:/ } <$fh>;

		close($fh);

		return map { s/.*://; chomp($_); ZHive::VM->get_vm_by_name($_) } @lines;
	}

	return ();
}


################################################################################
### HV Methods #################################################################
################################################################################

sub hv_list
{
	my ($self, @list) = @_;

	my $opts = {};
	if (ref($list[0]) eq 'HASH') {
		$opts = shift(@list);
	}

	return () if !@list;

	$self->_crm_mon();
	my $xml = $self->{_crm_mon_xml_nodes};

	foreach my $hv_name (keys %{ $xml }) {
		my $hv = $xml->{$hv_name};
		my $obj = $hv->{obj} = {};

		$hv->{host} = $hv_name; # Required to match on hostname
		$obj->{hv_name} = $hv_name;
		$obj->{hv_online} = $hv->{online} eq 'true' ? 1 : 0;
		$obj->{hv_standby} = $hv->{standby} eq 'true' ? 1 : 0;
		$obj->{hv_maint_mode} = $hv->{maintenance} eq 'true' ? 1 : 0;
		$obj->{hv_is_dc} = $hv->{is_dc} eq 'true' ? 1 : 0;
		$obj->{hv_node_id} = int $hv->{id} || undef;
		$obj->{hv_resources_running} = int $hv->{resources_running} || undef;
		$obj->{hv_attributes} = $hv->{attributes};
	}

	my $attrs = delete($opts->{attribute});

	my @hvs = grep {
			_hv_list_match($opts, $xml->{$_})
			&& _hv_list_attr_match($attrs, $xml->{$_}->{attributes});
		} $self->_get_hvs(@list);

	return map { ZHive::HV->new( %{ $xml->{$_}->{obj} } ) } @hvs;
}

sub _get_hvs
{
	my ($self, @hvs) = @_;

	return $self->_group_buildlist(ZHive::Config->paths->groups() . '/hv', $self->{_crm_mon_xml_nodes}, {}, @hvs);
}

sub _hv_list_match
{
	my ($opt, $h) = @_;

	return 0 unless defined($h);

	foreach my $key (keys %{ $opt }) {
		return 0 if (defined($opt->{$key}) && defined($h->{$key}) && $opt->{$key} ne $h->{$key});
	}

	return 1;
}

sub _hv_list_attr_match
{
	my ($opt, $h) = @_;

	if (! defined($opt) || ! @$opt) {
		return 1;
	}

	return 0 unless defined($h);

	foreach my $attr (@$opt) {
		my ($key, $value) = split('=', $attr);
		if (!defined($value)) {
			throw("Missing value when parsing '$attr', which should take the form of 'attribute=value'.");
		}

		return 0 unless defined($h->{$key});
		return 0 if ($h->{$key} ne $value);
	}

	return 1;
}

sub update_corosync_all
{
	my ($self, $hash) = @_;

	my @hvs = $self->hv_list('@all');
	my %requests;

	foreach my $hv (@hvs) {
		my $hostname = $hv->{hv_name};

		# If the host is not online, update authkeys the next time it comes online.
		if (! $hv->{hv_online}) {
			ZHive::Pacemaker->pcs(qw/property set --node/, $hostname, 'update_authkeys=1');
			next;
		}

		if ($hostname eq hostname()) {
			next;
		}

		$requests{$hostname} = ZHive::API::Request->new(host => $hostname);
		$requests{$hostname}->add($self)->update_corosync($hash);
	}

	async_send_requests(values(%requests));

	# Update locally since we skipped it above
	$self->update_corosync($hash);

	# Reload might move into ZHive::Corosync
	system(qw/systemctl --quiet is-active corosync.service/);
	if (($? >> 8) == 0) {
		system(qw/corosync-cfgtool -R/);
	}

	return 1;
}

# Note that update_corosync() does not reload Corosync, that should be
# done after all nodes have been updated. See update_corosync_all()
sub update_corosync
{
	my ($self, $hash) = @_;

	my @api_pubkeys;
	my @zhive_pubkeys;

	my @hvs = $self->hv_list('@all');
	foreach my $hv (@hvs) {
		my $api_pubkey = $hv->{hv_attributes}->{api_pubkey};
		if (defined($api_pubkey)) {
			push(@api_pubkeys, $api_pubkey);
		}

		my $zhive_pubkey = $hv->{hv_attributes}->{zhive_pubkey};
		if (defined($zhive_pubkey)) {
			push(@zhive_pubkeys, $zhive_pubkey);
		}
	}

	$self->_update_authkeys(
		'/root/.ssh/authorized_keys',
		'^command="zhive-api $SSH_ORIGINAL_COMMAND"',
		map { 'command="zhive-api $SSH_ORIGINAL_COMMAND" ' . $_ } @api_pubkeys);

	$self->_update_authkeys(
		ZHive::Config->paths->varlib() . '/.ssh/authorized_keys',
		'^command="/usr/bin/unison -server"',
		map { 'command="/usr/bin/unison -server" ' . $_ } @zhive_pubkeys);

	ZHive::Corosync::write_conf($hash);

	system(qw/systemctl --quiet is-active zhive-apid.service/);
	if (($? >> 8) == 0) {
		system(qw/systemctl reload zhive-apid.service/);
	}

	return 1;
}

sub _update_authkeys
{
	my ($self, $authorized_keys, $key_regex, @key_entries) = @_;

	my @lines;
	if (open(my $fh, '<', $authorized_keys)) {
		my $skip_until_next = 0;
		foreach my $line (<$fh>) {
			chomp($line);

			if ($skip_until_next) {
				if ($line =~ m!$key_regex! || $line =~ m!^\s*$!) {
					next;
				}
				else {
					$skip_until_next = 0;
				}
			}

			if ($line =~ m!^# ZHive API Public Key$!) {
				$skip_until_next = 1;
			}
			else {
				push(@lines, $line);
			}
		}

		close($fh);
	}
	else {
		$self->throw("Failed to open $authorized_keys: $!");
	}

	foreach my $key_entry (@key_entries) {
		push(@lines, "# ZHive API Public Key");
		push(@lines, $key_entry);
		push(@lines, "");
	}

	if (open(my $fh, '>', $authorized_keys)) {
		print $fh join("\n", @lines);
		close($fh);
	}
	else {
		$self->throw("Failed to open $authorized_keys: $!");
	}

	return 1;
}


################################################################################
### VM Methods #################################################################
################################################################################

sub vm_start
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ stopped => 1, managed => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No stopped or managed VMs found for the given names. Make sure they are running and managed.");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->cleanup(cib => $cib) if $vm->{vm_failed};
		$vm->enable(cib => $cib);
	}

	#my $events = ZHive::Pacemaker::Events->new();

	eval { $cib->commit() };

	return 1 if ($opts->{nowait});

	my %vms = map { $_->get_name() => 1 } @vms;
	my @failed_vms;

	do {
		@vms = $self->vm_list(keys(%vms));
		foreach my $vm (@vms) {
			my $vmname = $vm->get_name();
			if ($vm->{vm_failed} == 1) {
				push(@failed_vms, $vm);
				delete($vms{$vmname});
			}
			elsif ($vm->{vm_running} == 1) {
				delete($vms{$vmname});
			}
		}

		# TODO: Refactor this to use events. The issue right now is that if a VM
		# is being started on a different node, its events will not show up here.
		sleep 1;
	} while (keys(%vms));

	# If any VMs failed, disable them:
	foreach my $vm (@failed_vms) {
		$vm->disable();
	}

	if (@failed_vms) {
		$self->throw("The following VM(s) failed to start (see vm-cleanup(8)): \n" .
			join(' ', map { $_->get_name() . ": " . $_->{vm_failure_reason} . "\n" } @failed_vms));
	}

	return 1;
}

# TODO: allow passing of destroy option to vm->disable()
sub vm_stop
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ started => 1, notfailed => 1, managed => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("Cannot stop VM(s) if they are failed, unmanaged, or stopped. See vm-cleanup(8), vm-manage(8) or vm-start(8).");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	# TODO: Parallelize reboot/reset by using libvirt_reset/reboot over API
	foreach my $vm (@vms) {
		if ($opts->{reboot}) {
			$vm->reboot();
		}
		elsif ($opts->{reset}) {
			$vm->reset();
		}
		else {
			$vm->disable(power_cycle => $opts->{power_cycle}, destroy => $opts->{destroy}, cib => $cib);
		}
	}

	#my $events = ZHive::Pacemaker::Events->new();

	eval { $cib->commit() };

	return 1 if ($opts->{reboot});
	return 1 if ($opts->{power_cycle});
	return 1 if ($opts->{reset});
	return 1 if ($opts->{nowait});

	my %vms = map { $_->get_name() => 1 } @vms;
	my @failed_vms;

	do {
		@vms = $self->vm_list(keys(%vms));
		foreach my $vm (@vms) {
			my $vmname = $vm->get_name();
			if ($vm->{vm_running} == 0) {
				delete($vms{$vmname});
			}
			elsif ($vm->{vm_failed} == 1) {
				push(@failed_vms, $vm);
				delete($vms{$vmname});
			}
		}

		# TODO: Refactor this to use events. The issue right now is that if a VM
		# is being started on a different node, its events will not show up here.
		sleep 1;
	} while (keys(%vms));

	if (@failed_vms) {
		$self->throw("The following VM(s) failed to stop: " . join(' ', map { $_->get_name() } @failed_vms));
	}

	return 1;
}

sub vm_migrate
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ started => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No running VMs found in a clean state for the given name(s). Make sure that the VM(s) are not failed or unmanaged");
	}

	if (defined($opts->{host})) {
		@vms = grep { $_->{vm_location} ne $opts->{host} } @vms;
	}

	if (!@vms) {
		$self->throw("All specified VMs are already assigned to $opts->{host}.");
	}

	my @hvs;
	if (defined($opts->{host})) {
		@hvs = $self->hv_list({ online => 'true' }, $opts->{host});

		if (!@hvs) {
			$self->throw("Host '$opts->{host}' is not online or does not exist.");
		}
	}
	else {
		@hvs = $self->hv_list({ online => 'true' }, '@all');
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	my %vm_assignments;
	foreach my $vm (@vms) {
		my $vmname = $vm->get_name();
		my @disks = $vm->get_disks();

		foreach my $disk (@disks) {
			my $diskname = $disk->get_name();

			my $drbd_remote;
			my @drbd_remotes = grep { $_ ne $vm->{vm_location} } $disk->get_hosts();
			if (! defined($opts->{host}) && @drbd_remotes > 1) {
				$self->throw("$diskname has multiple peers, you must specify host.");
			}
			elsif (!@drbd_remotes) {
				$self->throw("Cannot determine DRBD peer for $diskname.");
			}
			else {
				$drbd_remote = $drbd_remotes[0];
			}

			if (defined($opts->{host}) && ! (grep { $_ eq $opts->{host} } @drbd_remotes)) {
				$self->throw("Cannot assign $vmname to $opts->{host}: $opts->{host} is not a peer of $diskname");
			}

			if (! defined($vm_assignments{$vmname})) {
				$vm_assignments{$vmname} = $drbd_remote;
			}
			elsif ($vm_assignments{$vmname} ne $drbd_remote) {
				$self->throw("DRBD $diskname attached to $vmname has a peer of $drbd_remote which is different from $vm_assignments{$vmname} as configured by other attached DRBDs!");
			}
		}

		$vm_assignments{$vmname} //= $opts->{host};
		if (!defined($vm_assignments{$vmname})) {
			my @remote_hvs = map { $_->get_name() } grep { $_->get_name() ne $vm->{vm_location} } @hvs;
			if (@remote_hvs > 1) {
				$self->throw("Cannot detect migrate destination for $vmname, you must specify host.");
			}
			else {
				$vm_assignments{$vmname} = $remote_hvs[0];
			}
		}

		$vm->assign(host => $vm_assignments{$vmname}, cib => $cib);
	}

	# We must have the events connection open before committing or the event might
	# show up before we "waitfor" it.
	my $events = ZHive::Pacemaker::Events->new();

	eval { $cib->commit() };

	return 1 if ($opts->{nowait});

	my %vms = map { $_->get_name() => 1 } @vms;
	my @failed_vms;

	do {
		@vms = $self->vm_list({ started => 1 }, keys(%vms));
		foreach my $vm (@vms) {
			my $vmname = $vm->get_name();
			if ($vm->{vm_location} eq $vm->{vm_assignment}) {
				delete($vms{$vmname});
			}
			elsif ($vm->{vm_failed} == 1) {
				push(@failed_vms, $vm);
				delete($vms{$vmname});
			}
		}

		my %waitfor_vms = %vms;
		while (keys(%waitfor_vms)) {
			my $event = $events->waitfor(alert_rsc => \%waitfor_vms, alert_task => '(migrate_(to|from)|stop)');
			my $rsc = $event->{alert_rsc};
			if ($rsc) {
				delete($waitfor_vms{$rsc});
			}
		}
	} while (keys(%vms));

	# If any VMs failed, reassign them to where they are running and clean up:
	foreach my $vm (@failed_vms) {
		$vm->assign(host => $vm->{vm_location}, cib => $cib);
		$vm->cleanup(cib => $cib);
	}
	eval { $cib->commit() };

	if (@failed_vms) {
		$self->throw("The following VM(s) failed to migrate: " . join(' ', map { $_->get_name() } @failed_vms), data => \@failed_vms);
	}

	return 1;
}

sub vm_assign
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list(@vm_names);

	if (!@vms) {
		$self->throw("No VMs found for the given names.");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->assign(%$opts, cib => $cib);
	}

	$cib->commit();

	return 1;
}

sub vm_snapshot
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return () if (! @vm_names);

	my @vms = $self->vm_list(@vm_names);

	if (!@vms) {
		$self->throw("No VMs found for the given names.");
	}

	my $num_disks = 0;
	my $deadline = delete($opts->{deadline});
	if ($deadline) {
		foreach my $vm (@vms) {
			$num_disks += $vm->get_disk_qty();
		}

		if ($num_disks) {
			# delay_per_disk needs to be in seconds but deadline is in minutes
			# We assume that each snapshot takes 2 seconds so we subtract it
			# from the delay
			$opts->{delay_per_disk} = (($deadline * 60) / $num_disks) - 2;
		}
	}

	my (%reqs, @snapshots);
	foreach my $vm (@vms) {
		my $vm_name = $vm->get_name();
		my $location;

		# If the VM is not running, then snapshot it locally.
		if ($vm->{vm_running}) {
			$location = $vm->{vm_location};
		}
		else {
			$location = hostname();
		}

		$reqs{$location} //= ZHive::API::Request->new(host => $location);
		my $req = $reqs{$location};
		$vm = $req->add($vm);

		push(@snapshots, $vm->snapshot(%$opts));
	}

	async_send_requests({ ignore_exceptions => 1 }, values(%reqs));

	my @return;
	my @exceptions;
	foreach my $snap (@snapshots) {
		my $e = ZHive::API::Request->result_ignored_exception($snap);
		if ($e) {
			push(@exceptions, $e);
		}
		else {
			push(@return, ZHive::API::Request->result($snap));
		}
	}

	if (@exceptions) {
		$self->throw("Exceptions found while snapshotting VMs.", exception_list => \@exceptions);
	}

	return sort { $a->snapshot_name() cmp $b->snapshot_name() } @return;
}

sub vm_snapshot_delete
{
	my ($self, @vm_snapshot_names) = @_;

	my $opts = {};
	if (ref($vm_snapshot_names[0]) eq 'HASH') {
		$opts = shift(@vm_snapshot_names);
	}

	return 0 if !@vm_snapshot_names;

	my @snapshots;
	foreach my $snap_name (@vm_snapshot_names) {
		my $snap;
		if (ref($snap_name) eq 'ZHive::VM::Snapshot') {
			$snap = $snap_name;
		}
		else {
			$snap = ZHive::VM::Snapshot->get_snapshot($snap_name);
		}
		push(@snapshots, $snap);
	}

	# Get the names and hosts of all LVs for all VMs.
	my %lv_names_by_host;
	foreach my $snapshot (@snapshots) {
		my $disk_hosts = $snapshot->get_disk_hosts();
		my $date = $snapshot->snapshot_date();
		my $tag = $snapshot->snapshot_tag();
		foreach my $lv_name (keys %$disk_hosts) {
			foreach my $host (@{ $disk_hosts->{$lv_name} }) {
				push(@{ $lv_names_by_host{$host} }, "${date}_${tag}_$lv_name");
			}
		}
	}

	# Get the list of LVs for each Snapshot object on each host
	my %lvs_results;
	my %requests;
	foreach my $host (keys %lv_names_by_host) {
		$requests{$host} = ZHive::API::Request->new(host => $host);
		$lvs_results{$host} = $requests{$host}->add('ZHive::Device::Disk::DM::LVM')->lv_list(lv_name => $lv_names_by_host{$host});
	}
	async_send_requests(values(%requests));

	# Delete the LVs for each Snapshot object on each host
	foreach my $host (keys %lv_names_by_host) {
		my @lvs = $requests{$host}->result($lvs_results{$host});
		foreach my $lv (@lvs) {
			$requests{$host}->add($lv)->delete();
		}
	}
	async_send_requests(values(%requests));

	# unison will handle remote deletions of snapshot files, so just do it locally.
	foreach my $snapshot (@snapshots) {
		$snapshot->delete();
	}

	return 1;
}

sub vm_revert
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @revert_to_names = grep { ZHive::Device::Disk::_snapshot_name_valid($_) } @vm_names;
	my %revert_to_vms = map {
			my %h;
			@h{qw/date tag vm_name/} = ZHive::Device::Disk::_snapshot_name_parse($_);
			($h{vm_name} => \%h)
		} @revert_to_names;

	@vm_names = grep { ! /_/ } @vm_names;
	my @vms = $self->vm_list(@vm_names, keys(%revert_to_vms));

	if ($opts->{destroy}) {
		$self->vm_stop({ destroy => 1 }, map { $_->get_name() } @vms);
		# Get the list again to update flags like vm_running
		@vms = $self->vm_list(@vm_names, keys(%revert_to_vms));
	}

	if (!@vms) {
		$self->throw("No VMs found for the given names.");
	}

	if (@vm_names && !defined($opts->{date})) {
		$self->throw("Date must be specified.");
	}

	foreach my $vm (@vms) {
		my $vm_name = $vm->get_name();

		if ($vm->{vm_running}) {
			$self->throw($vm_name . " is running, will not revert unless destroy is specified.");
		}

		my $backup_date = $opts->{backup_date} // ZHive::Date->new();
		my $backup_tag = $opts->{backup_tag} // 'reverted';

		# We skip the disk snapshots because drbd_revert renames the lower level devices
		# to their backup tag/date. This creates a backup snapshot of the VM that is not
		# used again in this function.
		ZHive::VM::Snapshot->from_vm($vm,
			tag => $backup_tag,
			date => $backup_date,
			skip_disk_snapshots => 1);

		my %revert_opts;
		if (defined($revert_to_vms{$vm_name})) {
			$revert_opts{date} = $revert_to_vms{$vm_name}->{date};
			$revert_opts{tag} = $revert_to_vms{$vm_name}->{tag};
		}
		else {
			$revert_opts{date} = $opts->{date};
			$revert_opts{tag} = $opts->{tag};
		}

		my $snap = ZHive::VM::Snapshot->new(%revert_opts, vm_name => $vm->get_name());
		$vm->libvirt_define($snap->get_xml());

		my @drbds;
		my @disks = $vm->get_disks();
		foreach my $disk (@disks) {
			my $drbd;
			if (ref($disk) eq 'ZHive::Device::Disk::DM::LUKS') {
				$drbd = $disk->get_ll_dev();
			}
			else {
				$drbd = $disk;
			}

			if (ref($drbd) ne 'ZHive::Device::Disk::DRBD') {
				$self->throw("vm_revert: Only LUKS on top of DRBD and DRBD disks are currently supported.", data => { disk => $disk, ll_dev => $drbd });
			}

			$drbd->waitfor(role => 'Secondary', peer => 'Secondary', timeout => 10);
			push(@drbds, $drbd);
		}

		$self->drbd_revert({ %revert_opts, backup_tag => $backup_tag, backup_date => $backup_date }, @drbds);

		if ($vm->{vm_running}) {
			$vm->enable();
		}
	}

	return 1;
}

# TODO: Come up with a way to get disks from XML
sub vm_add_from_snapshot
{
	my ($self, $snapshot, $new_name, @devices) = @_;

	my $snap = ZHive::VM::Snapshot->get_snapshot($snapshot);

	my $date = $snap->snapshot_date();
	my $tag = $snap->snapshot_tag();
	my $vmname = $snap->get_name();

	$new_name //= $vmname;
	if ($self->vm_list($new_name)) {
		$self->throw("$new_name already exists. aborting.");
	}

	my @interfaces = $snap->find_devices('interface');
	my @snap_disks = grep { ref($_) !~ /Removable/ } $snap->find_devices('disk');

	my @drbd_names;

	# If the VM being imported is not getting a new name, then don't make any changes
	# such as UUID and MAC addresses.
	if ($vmname eq $new_name) {
		@drbd_names = map { 
			ZHive::Device::Disk::_snapshot_name(
				name => $_->get_name(),
				tag => $tag,
				date => $date)
		} @snap_disks;
	}
	else {
		$snap->set_name($new_name);
		$snap->delete_uuid();

		$_->delete_mac() foreach @interfaces;

		my $i = 0;
		foreach my $snap_disk (@snap_disks) {
			push(@drbd_names,
				ZHive::Device::Disk::_snapshot_name(
					name => $snap_disk->get_name(),
					tag => $tag,
					date => $date)
				. ":${new_name}_$i");
			$i++;
		}
	}

	my @new_drbds = $self->drbd_add({ from_snapshot => 1 }, @drbd_names);
	for (my $i = 0; $i < @snap_disks; $i++) {
		# Ordinarily you might want to use get_twig->copy so that the destination
		# is not modifying the same object. In this case, we don't care because
		# that object will go out of scope when this function returns. In addition,
		# we wish to modify the device inside the existing XML twig heirarchy so
		# in fact copy would break that.
		$new_drbds[$i]->set_twig($snap_disks[$i]->get_twig());

		# Since we using the snapshot origin twig, the path to the disk must
		# be updated with the new path.
		$new_drbds[$i]->update_disk_path();
	}

	return ZHive::VM->import_xml($snap->get_twig(), @devices);
}

sub vm_add
{
	my ($self, %vm) = @_;

	$vm{type} //= 'kvm';

	my $xml = ZHive::Template::parse_template('emulators', $vm{type}, %{ $vm{template} });

	my @devices = @{ $vm{devices} };

	my $num = 0;
	foreach my $drbd_orig (@{ $vm{drbd_disks} }) {
		my %drbd = %$drbd_orig;
		my $drbd_name = $drbd{name};
		$drbd_name //= $vm{template}->{name} . "_$num";

		my ($drbd_obj) = $self->drbd_add({ size => $drbd{size} }, $drbd_name);

		# Prepare to template variables
		if (defined($drbd{type})) {
			if ($drbd{type} !~ m!^(disk)?/!) {
				$drbd{type} = "disk/$drbd{type}";
			}
		}
		else {
			$drbd{type} = 'disk';
		}

		$drbd{vol} = $drbd_obj->get_path();
		delete($drbd{size});
		delete($drbd{name});

		$drbd_obj->load_template(%drbd);

		push(@devices, $drbd_obj);

		$num++;
	}

	my $vm = ZHive::VM->import_xml($xml, @devices);

	return $vm;
}

sub vm_import
{
	my ($self, @xml_files) = @_;

	my @vm_xmls;
	foreach my $xml_file (@xml_files) {
		my $xml;
		if (open(my $fh, '<', $xml_file)) {
			local $/;
			$xml = <$fh>;
			close($fh);
		}
		else {
			$self->throw("Could not open file $xml_file: $!");
		}

		push(@vm_xmls, $xml);
	}

	my @vms;
	foreach my $xml (@vm_xmls) {
		push(@vms, ZHive::VM->import_xml($xml));
	}

	return @vms;
}

sub vm_delete
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if ! @vm_names;

	my @vms = $self->vm_list({ stopped => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No stopped VMs found for the given names.");
	}

	my @hvs = $self->hv_list({ online => 'true' }, '@all');

	my @exceptions;
	my %req;
	foreach my $vm (@vms) {
		my $date = ZHive::Date->new();

		my @disks;

		try {
			# Skip disks because they are deleted below.
			ZHive::VM::Snapshot->from_vm($vm,
				date => $date,
				tag => 'deleted',
				skip_disk_snapshots => 1);
		};
		catch {
			# If we catch an exception here, chances are $vm does not exist in libvirt
			push(@exceptions, $@);
		};

		try {
			@disks = $vm->get_disks();
		};
		catch {
			# If we catch an exception here, chances are $vm does not exist in libvirt
			push(@exceptions, $@);
		};

		foreach my $disk (@disks) {
			try {
				$disk->delete(date => $date);
			};
			catch {
				# If we catch an exception here, chances are $disk was deleted previously
				push(@exceptions, $@);
			};
		}

		foreach my $hv (@hvs) {
			my $hv_name = $hv->get_name();
			$req{$hv_name} //= ZHive::API::Request->new(host => $hv_name);
			$req{$hv_name}->add($vm)->libvirt_undefine();
		}
	}

	async_send_requests({ ignore_undef_objects => 1, ignore_exceptions => 1 }, values(%req));

	foreach my $vm (@vms) {
		$vm->delete();
	}

	if (@exceptions) {
		$self->throw(
			"Exceptions were found while deleting VMs. Depending on what went wrong, " .
			"it may be necessary to manually delete disk(s) using drbd-delete(8).",
			data => \@exceptions
		);
	}

	return 1;
}

sub vm_device_attach
{
	my ($self, $vm_name, @devices) = @_;

	if ($vm_name =~ m/^\@/) {
		$self->throw("Attaching to a group of VMs is not supported.");
	}

	my $vm = ZHive::VM->get_vm_by_name($vm_name);

	if (! defined($vm)) {
		$self->throw("Could not find vm $vm_name.");
	}

	my $location = $vm->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $remote = $req->add($self);
		my $ret = $remote->vm_device_attach($vm_name, @devices);
		async_send_requests($req);

		return $req->result($ret);
	}

	return $vm->attach_devices(@devices);
}

sub vm_device_detach
{
	my ($self, $vm_name, $devtype, @match_list) = @_;

	if ($vm_name =~ m/^\@/) {
		$self->throw("Attaching to a group of VMs is not supported.");
	}

	my $vm = ZHive::VM->get_vm_by_name($vm_name);

	if (! defined($vm)) {
		$self->throw("Could not find vm $vm_name.");
	}

	my $ret;

	my $location = $vm->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $remote = $req->add($self);
		$ret = $remote->vm_device_detach($vm_name, $devtype, @match_list);
		async_send_requests($req);

		$ret = $req->result($ret);
	}
	else {
		my @devices = $vm->find_devices($devtype, @match_list);
		if (@devices == 0) {
			$self->throw("No devices matched your removal specification.");
		}
		elsif (@devices > 1) {
			$self->throw("More than one device matched your removal specification, be more specific.");
		}

		$ret = $vm->detach_devices(@devices);
	}

	return $ret;
}

sub vm_device_media
{
	my ($self, $opts, $vm_name, @match_filters) = @_;

	my ($vm) = $self->vm_list($vm_name);

	if (! $vm) {
		$self->throw("Could not find VM $vm_name.");
	}

	my $location = $vm->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $remote = $req->add($self);
		my $ret = $remote->vm_device_media($opts, $vm_name, @match_filters);
		async_send_requests($req);

		return $req->result($ret);
	}

	my $type = $opts->{type};
	$type //= 'cdrom';

	my @devices = $vm->find_devices('disk', "disk.device=$type", @match_filters);
	if (! @devices) {
		$self->throw("No $type drive found given provided filter list.");
	}

	my $updated_device;
	if ($opts->{insert}) {
		foreach my $device (@devices) {
			next if $device->has_media();
			$device->insert($opts->{insert});
			$updated_device = $device;
			last;
		}

		if (! defined($updated_device)) {
			$self->throw("All $type drives already have media. Eject first.");
		}
	}
	elsif ($opts->{eject}) {
		my @devices_with_media;
		foreach my $device (@devices) {
			push(@devices_with_media, $device) if $device->has_media();
		}

		if (@devices_with_media == 1) {
			$updated_device = $devices_with_media[0];
			$updated_device->eject();
		}
		elsif (@devices_with_media > 1) {
			$self->throw("More than one $type was found with media in it. Please be more specific.");
		}
		else {
			$self->throw("No $type with media was found.");
		}
	}
	else {
		$self->throw("You must specify either insert or eject");
	}

	if ($updated_device) {
		if ($opts->{config_only}) {
			$vm->commit_xml();
		}
		else {
			$vm->update_device($updated_device);
		}
	}

	return 1;
}

sub vm_device_update
{
	my ($self, $opts, $vm_name, @filter) = @_;

	my ($vm) = $self->vm_list($vm_name);
	if (! $vm) {
		$self->throw("Could not find VM $vm_name.");
	}

	my $location = $vm->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $remote = $req->add($self);
		my $ret = $remote->vm_device_update($opts, $vm_name, @filter);
		async_send_requests($req);

		return $req->result($ret);
	}

	my @devices = $vm->find_devices($opts->{type}, @filter);
	if (@devices > 1) {
		$self->throw("More than one device was found. Please be more specific.");
	}

	my $device = $devices[0];
	if (! defined($device)) {
		$self->throw("No devices found.");
	}

	if (@{ $opts->{update} }) {
		my %attributes;
		foreach my $attribute (@{ $opts->{update} }) {
			my ($attr, $val) = split(/=/, $attribute);
			if (! defined($attr) || ! defined($val)) {
				$self->throw("Updated requires the format xml.path.attr=val: '$attribute'");
			}

			if (defined($val)) {
				$attributes{$attr} = $val;
			}
			else {
				$attributes{$attr} = '';
			}
		}

		$device->set_twig_attr(%attributes);
	}

	if (@{ $opts->{delete} }) {
		$device->del_twig_attr(@{ $opts->{delete} });
	}

	my $ret;
	if ($opts->{get_xml_only}) {
		$vm->get_twig()->set_pretty_print('indented');
		$ret = $vm->get_xml();
	}
	elsif ($opts->{config_only}) {
		$ret = $vm->commit_xml();
	}
	else {
		$ret = $vm->update_device($device);
	}

	return $ret;
}

sub vm_config
{
	my ($self, $opts, $vm_name) = @_;

	my ($vm) = $self->vm_list($vm_name);
	if (! $vm) {
		$self->throw("Could not find VM $vm_name.");
	}

	my $location = $vm->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $remote = $req->add($self);
		my $ret = $remote->vm_config($opts, $vm_name);
		async_send_requests($req);
		$vm->config_sync();

		return $req->result($ret);
	}

	if ($opts->{vcpus_max} && !$opts->{config_only} && $vm->is_active()) {
		$self->throw("vcpus_max can only be updated if config_only or if the VM is stopped");
	}
	if ($opts->{memory_max} && !$opts->{config_only} && $vm->is_active()) {
		$self->throw("memory_max can only be updated if config_only or if the VM is stopped");
	}

	my %update_opts;
	$update_opts{config_only} = $opts->{config_only};

	my $commit = 0;
	if ($opts->{boot_order}) {
		my @devices;
		foreach my $type (split(/,/, $opts->{boot_order})) {
			if ($type eq 'cdrom') {
				push(@devices, $vm->find_devices('disk', 'disk.device=cdrom'));
			}
			elsif ($type eq 'floppy') {
				push(@devices, $vm->find_devices('disk', 'disk.device=floppy'));
			}
			elsif ($type eq 'disk') {
				push(@devices, $vm->find_devices($type, 'disk.device=disk'));
			}
			elsif ($type eq 'net') {
				push(@devices, $vm->find_devices('interface'));
			}
			else {
				push(@devices, $vm->find_devices(undef, $type));
			}
		}

		$vm->set_boot_order(@devices);
		$commit = 1;
	}

    # Libvirt updates the config immediately, whereas, our set functions do not update
    # until a $vm->commit_xml. If both memory and memory_max are being set, they must
    # be done together, so we don't use libvirt_set_memory, but instead user set_memory.
    # This is the same for vcpus. This makes the next two sections a bit complicated
	# but prevents ordering errors.
	if ($opts->{memory}) {
		if ($vm->is_active() && ! $opts->{config_only}) {
			$vm->libvirt_set_memory(\%update_opts, $opts->{memory});
		}
		else {
			$vm->set_memory($opts->{memory});
			$commit = 1;
		}
	}

	if ($opts->{memory_max}) {
		$vm->set_max_memory($opts->{memory_max});
		$commit = 1;
	}

	# Same as above but for CPUs.
	if ($opts->{vcpus}) {
		if ($vm->is_active() && ! $opts->{config_only}) {
			$vm->libvirt_set_vcpus(\%update_opts, $opts->{vcpus});
		}
		else {
			$vm->set_vcpus($opts->{vcpus});
			$commit = 1;
		}
	}

	if ($opts->{vcpus_max}) {
		$vm->set_max_vcpus($opts->{vcpus_max});
		$commit = 1;
	}

	$vm->commit_xml() if $commit;

	return 1;
}

sub vm_manage
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ unmanaged => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No unmanaged VMs found for the given names.");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->manage(cib => $cib);
	}

	eval { $cib->commit() };

	return 1;
}

sub vm_unmanage
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ managed => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No managed VMs found for the given names.");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->unmanage(cib => $cib);
	}

	eval { $cib->commit() };

	return 1;
}

sub vm_cleanup
{
	my ($self, @vm_names) = @_;

	my $opts = {};
	if (ref($vm_names[0]) eq 'HASH') {
		$opts = shift(@vm_names);
	}

	return 0 if !@vm_names;

	my @vms = $self->vm_list({ failed => 1 }, @vm_names);

	if (!@vms) {
		$self->throw("No failed VMs found for the given names.");
	}

	$opts->{cib} //= ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->cleanup(%$opts);
	}

	eval { $opts->{cib}->commit() };

	return 1;
}

sub vm_list
{
	my ($self, @list) = @_;

	my $opts = {};
	if (ref($list[0]) eq 'HASH') {
		$opts = shift(@list);
	}

	return () if !@list;

	@list = map { ref($_) ? $_->get_name() : $_ } @list;

	# Calculate assignments by score
	my $rsc_location = ZHive::Pacemaker->location_info();
	my $vm_assignments;
	foreach my $vmname (keys %{ $rsc_location }) {
		foreach my $c (values %{ $rsc_location->{$vmname} }) {
			# Pacemaker will only start a resource on a node with a positive score, so skip
			# negative scores:
			next if ($c->{score} < 0);
			if (!defined($vm_assignments->{$vmname}) || $vm_assignments->{$vmname}->{score} < $c->{score}) {
				$vm_assignments->{$vmname} = $c;
			}
		}
	}

	$self->_crm_mon();
	my $xml = $self->{_crm_mon_xml_resources};

	# Filter the resources to process
	my @resources = $self->_get_vms(@list);
	@resources = grep { _vm_list_match($opts, $xml->{$_}) } @resources;

	my @ret;

	# Add metadata to the object
	foreach my $vm_name (@resources) {
		my $r = $xml->{$vm_name};
		my $obj = $r->{obj} = {};

		$obj->{vm_name} = $vm_name;
		$obj->{vm_running} = $r->{active} eq 'true' ? 1 : 0;
		$obj->{vm_failed} = $r->{failed} eq 'true' ? 1 : 0;
		$obj->{vm_failure_reason} = $r->{failure_reason} if $obj->{vm_failed};
		$obj->{vm_unmanaged} = $r->{managed} eq 'false' ? 1 : 0;
		$obj->{vm_role} = $r->{role};

		if ($r->{active} eq 'true') {
			my @a;
			eval{ ($obj->{vm_location}, @a) = keys (%{ $r->{node} || {} }) };
		}
		else {
			$obj->{vm_location} = $vm_assignments->{$vm_name}->{node};
		}
		$obj->{vm_assignment} = $vm_assignments->{$vm_name}->{node};

		# Build the VM object to return;
		push @ret, ZHive::VM->new( %{ $obj } );
	}

	return @ret;
}

sub _get_vms
{
	my ($self, @res) = @_;

	return $self->_group_buildlist(ZHive::Config->paths->groups() . '/vm', $self->{_crm_mon_xml_resources}, {}, @res);
}

sub _vm_list_match
{
	my ($opt, $r) = @_;

	return 0 unless defined($r);
	return 0 unless $r->{resource_agent} eq 'ocf::zhive:vm-drbd';

	return 0 if !$opt->{stopped} && $opt->{host} && !defined $r->{node}->{$opt->{host}};
	return 0 if $opt->{started} && $r->{active} eq 'false';
	return 0 if $opt->{stopped} && !defined($opt->{host}) && $r->{active} eq 'true';
	return 0 if $opt->{stopped} && defined($opt->{host}) && defined($r->{node}) && defined($r->{node}->{$opt->{host}});
	return 0 if $opt->{failed} && $r->{failed} eq 'false';
	return 0 if $opt->{notfailed} && $r->{failed} eq 'true';
	return 0 if $opt->{unmanaged} && $r->{managed} eq 'true';
	return 0 if $opt->{managed} && $r->{managed} eq 'false';
	return 0 if $opt->{role} && lc($r->{role}) ne lc($opt->{role});

	return 1;
}


################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _crm_mon
{
	require XML::LibXML::Simple;

	my $self = shift;

	$self->{_crm_mon_xml} = popen(qw/crm_mon -r -X/);
	if (($? >> 8) != 0) {
		$self->throw("crm_mon exited with an error. Is pacemaker running? $! " . ($? >> 8));
	}

	$self->{_crm_mon_xml} = XML::LibXML::Simple::XMLin($self->{_crm_mon_xml}, ForceArray => [ 'node', 'resource', 'failure', 'attribute' ], ContentKey => '-value');

	my $xml = $self->{_crm_mon_xml};

	if (defined($xml->{resources}) && defined($xml->{resources}->{resource})) {
		$self->{_crm_mon_xml_resources} = $xml->{resources}->{resource};
	}
	else {
		$self->{_crm_mon_xml_resources} = {};
	}

	# In some new version of Pacemaker, crm_mon -r -X stopped reporting failed VMs using the "failed" attribute.
	# Now it reports a failure if there exists any failures in the <failures> structure. If this is the case, then
	# poke the resource "failed" flag as true.
	if (exists($xml->{failures}) && exists($xml->{failures}->{failure}) && ref($xml->{failures}->{failure}) eq 'ARRAY') {
		foreach my $failure (@{ $xml->{failures}->{failure} }) {
			my $res = $failure->{op_key};
			$res =~ s/_.*//;

			# Cloned resources are missed above, don't populate their failure state.
			next unless defined($self->{_crm_mon_xml_resources}->{$res});

			$self->{_crm_mon_xml_resources}->{$res}->{failed} = 'true';
			$self->{_crm_mon_xml_resources}->{$res}->{failure_reason} = $failure->{exitreason};
		}
		#my @failures = @{ $xml->{failures}->{failure} };
		#my @failed_resources = map { my $op = $_->{op_key}; $op =~ s/_.*//; $op } @failures;
		#$self->{_crm_mon_xml_resources}->{$_}->{failed} = 'true' foreach @failed_resources;
	}

	if (defined($xml->{nodes}) && defined($xml->{nodes}->{node})) {
		$self->{_crm_mon_xml_nodes} = $xml->{nodes}->{node};

		if (defined($xml->{node_attributes})
				&& ref($xml->{node_attributes}) eq 'HASH'
				&& defined($xml->{node_attributes}->{node})) {
			foreach my $node (keys(%{ $xml->{node_attributes}->{node} })) {
				next unless defined($xml->{node_attributes}->{node}->{$node});
				next unless ref($xml->{node_attributes}->{node}->{$node});
				next unless defined($xml->{node_attributes}->{node}->{$node}->{attribute});
				$self->{_crm_mon_xml_nodes}->{$node}->{attributes} = $xml->{node_attributes}->{node}->{$node}->{attribute};
			}
		}
	}
	else {
		$self->throw("Unable to find node tree from crm_mon.");
	}

	return $self->{_crm_mon_xml};

}

sub _group_buildlist
{
	my ($self, $dir, $xml, $seen, @list) = @_;
	my @ret;

	foreach my $r (@list) {
		if ($r eq '@all') {
			push @ret, sort grep { !$seen->{$_}++ } keys (%$xml);
		}
		elsif ($r =~ /^\@/) {
			next if $seen->{$r}++;	# Actually, this is a group, but no cycles...

			my $group = $r;
			$group =~ s/^\@//;

			my @list;
			if (open(my $in, '<', "$dir/$group")) {
				@list = <$in>;
				chomp foreach (@list);
				push @ret, $self->_group_buildlist($dir, $xml, $seen, @list);
				close($in);
			}
			else {
				$self->throw("Warning: Group \@$group doesn't exist.");
			}
		}
		else {
			push @ret, $r if !$seen->{$r}++;
		}
	}

	return @ret;
}

# This is a slow operation because it does a dumpxml for all local and remove VMs
# in order to find all disks attached to all VMs to generate a cache.
sub _map_drbd_to_pcs
{
	my $self = shift;

	my (%requests, %drbds, %vm_reqs);
	foreach my $vm ($self->vm_list('@all')) {
		my $attr = $vm->get_pcs_attr(type => 'meta', key => 'config_last_updated');

		my ($hv, $update_time) = split (/,/, $attr) if defined $attr;
		$hv //= $vm->{vm_location};
		$hv //= hostname();

		$requests{$hv} //= ZHive::API::Request->new(host => $hv);

		my $vm_name = $vm->get_name();
		$vm_reqs{$vm_name} = $requests{$hv};

		$vm = $requests{$hv}->add($vm);
		$drbds{$vm_name} = $vm->get_drbd_disks();
	}

	async_send_requests({ ignore_exceptions => 1 }, values(%requests));

	open(my $out, '>', drbd_pcs_cache)
		or $self->throw("Cannot open " . drbd_pcs_cache . ": $!");

	print $out "# This is an automatically generated file by /usr/libexec/map-drbd-to-pcs - do not modify!\n";
	print $out "# start_prio:drbd_resource:pacemaker_resource\n\n";

	my @exceptions;
	foreach my $vm_name (keys %drbds) {
		my $req = $vm_reqs{$vm_name};

		my $e = $req->result_ignored_exception($drbds{$vm_name});
		if ($e) {
			push(@exceptions, $e);
			next;
		}

		my @disks = $req->result($drbds{$vm_name});
		foreach my $disk (@disks) {
			my $drbd_name = $disk->get_name();
			$drbd_name =~ s/-luks//;

			print $out "0:$drbd_name:$vm_name\n";
		}
	}

	close($out);

	if (@exceptions) {
		$self->throw("Exceptions found while processing _map_drbd_to_pcs ^", exception_list => \@exceptions);
	}

	return 1;
}

1;
__END__

=head1 NAME

ZHive - Used to query and manage ZHive


=head1 SYNOPSIS

    use ZHive;

    my $z = ZHive->new();

    # get a list of DRBDs
    my @drbds = $z->drbd_list();


=head2 Parent

L<ZHive::Object>


=head2 General Methods

=over 4

=item my @pools = $z->get_pools(I<$pool_name>);

Returns an array of L<ZHive::Device::Disk::DM::LVM::LV::Thinpool>
objects.


I<$pool_name> is optional and can be either the pool name, or
vg_name/pool_name. Either way, it must define a unique pool.


=item my $pool = $z->get_pool(I<$pool_name>);

Returns a L<ZHive::Device::Disk::DM::LVM::LV::Thinpool> object. Throws
if more than one pool is found. You may define a default pool in
/etc/zhive/zhive.conf.

I<$pool_name> is optional and can be either the pool name, or
vg_name/pool_name. Either way, it must define a unique pool.

=item my $libvirt_connection = $z->libvirt(I<$reset>);

Returns a L<Sys::Virt> object with a local connection. The connection
is cached so that subsequent calls does not create a new connection. if
I<$reset> evaluates true, the cache is ignored and a new connection is
established.

=back


=head2 DRBD Methods

=over 4

=item my @drbds = $z->drbd_add(I<\%opts>, I<@drbd_names>);

Creates a new DRBD for each DRBD name passed. Returns an array of
L<ZHive::Device::Disk::DRBD> objects wrapped by L<ZHive::API::Client>
objects.

Allowed options are:

=over 4

=item size => I<size>

Size of the DRBD(s) to be added. This option is required.

=item remote => I<host>

The remote I<host> to be used for the DRBD(s) to be added. Required unless
local_only is specified.

=item local_only => 1

Only added the DRBD(s) locally.

=back


=item $z->drbd_import(I<\%opts>, I<@drbd_names>);

Import DRBD(s) from the specified remote host, updating host information
on remote host as well.

Allowed options are:

=over 4

=item remote_host => I<host>

The remote I<host> to import the DRBD(s) from.

=item connect => 1

Connect the DRBD(s) after they are imported. See
L<drbd-reconnect(8)> if you wish to throttle the connections.

=item no-peer-connect => 1

Do not connect DRBD(s) on the peer after import.

=back


=item $z->drbd_ll_dev_snapshot(I<\%opts>, I<@drbd_names>);

Snapshots the lower level of device for all DRBDs passed.

Allowed options are:

=over 4

=item disconnect => 1

Disconnect DRBD(s) before snapshotting, ensuring a consistent state.

=item no_reconnect => 1

Do not reconnect DRBD(s) after disconnecting. Assuming { disconnect => 1 }

=item local => 1

Only snapshot locally.

=item remote => 1

Only snapshot remotely.

If both I<local> and I<remote> are specified, the effect is the same as
neither being specified.

=item setactivationskip => I<y>|I<n>

Set the activation skip flag. Defaults to I<y>. See L<lvcreate(8)>
for more information.

=item name => I<name>

Set the name of the snapshot to I<name>. This option can only be used
if snapshotting a single DRBD's lower level device.

=item date => I<date>

Set the date of the snapshot(s) to I<date>, which is a L<ZHive::Date> object.

=item tag => I<tag>

Set the tag of the snapshot(s) to I<tag>.

=back


=item my @drbds = $z->drbd_clone(I<\%opts>, I<@drbd_names>);

Clones the first DRBD in I<@drbd_names> as each subsequently passed
DRBD.

Allowed options are:

=over 4

=item disconnect => 0|1

Disconnect the DRBD prior to cloning it. Default is 1.

=item snap_local => 0|1

Only clone locally. Default is 0.

=item date => I<date>

Set the date of the clone(s) to I<date>, which is a L<ZHive::Date> object.

=item tag => I<tag>

Set the tag of the clone(s) to I<tag>.

=back


=item $z->drbd_revert(I<\%opts>, I<@drbd_names>);

Revert the DRBD(s) to the snapshots of the specified date and tag, if
they exist. You can also specify the snapshots themselves, instead of
the tag, date, and name.

Allowed options are:

=over 4

=item local_only => 1

Only revert the DRBD(s) locally.

=item rsync_peer => 1

Resync the peer after reversion. This is useful when you are only
reverting locally but need the DRBD(s) to be resynced.

=item date => I<date>

Date of the snapshot(s) to revert from, which is a L<ZHive::Date> object.

=item tag => I<tag>

Tag of the snapshot(s) to revert from.

=back


=item $z->drbd_delete(I<\%opts>, I<@drbd_names>)

Delete the specified DRBD(s). The lower level devices for deleted DRBDs
are renamed to I<date>_deleted_<name>. Allowed options are:

=over 4

=item local => 1

Only delete the DRBD(s) locally.

=back


=item my $vm = $z->drbd_get_vms(I<$drbd>);

Returns a VM object if $drbd is attached to said VM. $drbd is a
L<ZHive::Device::Disk::DRBD> object.


=item my @drbds = $z->drbd_list(I<\%opts>, I<@drbd_names>);

Return a list of L<ZHive::Device::Disk::DRBD> objects given filter
options and a list of names or groups (e.g. @all) of DRBDs.

Allowed options are:

=over 4

=item cache => 1

If specified, use cache from previous calls.

=item ll_dev => I<ll_dev>

Lower level device of the DRBD(s).

=item role => I<role>

Local role of the DRBD(s).

=item peer => I<role>

Peer role of the DRBD(s).

=item disk => I<dstate>

Local disk state of the DRBD(s).

=item pdsk => I<dstate>

Peer disk state of the DRBD(s).

=item cstate => I<cstate>

Local connection state of the DRBD(s).

Valid B<role>: Primary, Secondary, Unknown

Valid B<dstate>: UpToDate, Outdated, Inconsistent, Diskless, DUnknown,
Consistent

Valid B<cstate>: Connected, StandAlone, WFConnection, SyncSource,
SyncTarget, PausedSyncS, PausedSyncT, VerifyS, VerifyT, Unconfigured

=back

=back


=head2 HV Methods

=over 4

=item my @hvs = $z->hv_list(I<\%opts>, I<@hv_names>);

Returns a list of L<ZHive::HV> objects given filter options and a
list of names or groups (e.g. @all) of HVs.

Allowed options are:

=over 4

=item online => I<true>|I<false>

Return HVs that are online if set to true, otherwise returns HVs that
are offline.

=item standby => I<true>|I<false>

Returns HVs that are set to standby if set to true, otherwise returns HVs
that are active.

=item is_dc => I<true>|I<false>

Returns HVs that are domain controllers, otherwise returns HVs that are not.

=item id => I<id>

Returns an HV object with the id I<id>

=back

=back


=head2 VM Methods

=over 4

=item $z->vm_start([I<\%opts>, ]I<@vm_names>);

Start each VM in I<@vm_names>.

Allowed options are:

=over 4

=item nowait => 1

If specified, do not wait for each VM to start prior to returning.

=back


=item $z->vm_stop([I<\%opts>, ]I<$vm_names>);

Stop each VM in I<@vm_names>.

Allowed options are:

=over 4

=item reboot => 1

Instead of stopping I<$vm_name>, reboot it.

=item reset => 1

Instead of stopping I<$vm_name>, reset it.

=item power_cycle => 1

Instead of stopping I<$vm_name>, power cycle it. This is effectively a
shutdown and start up. If used with C<destroy>, then I<$vm_name> will
be destroyed and then started up.

=item destroy => 1

If specified, destroy the VM instead of issuing a graceful shutdown.

=item nowait => 1

If specified, do not wait for each VM to start prior to returning.

=back


=item $z->vm_migrate([I<\%opts>, ]I<@vm_names>);

Migrate each VM in I<@vm_names> to the specified host. If no host is
specified, migrates each VM to its other host.

Allowed options are:

=over 4

=item host => I<$host>

Assign each I<@vm_name> to I<$host>.

=item nowait => 1

If specified, do not wait for each VM to migrate prior to returning.

=back


=item $z->vm_assign([I<\%opts>, ]I<@vm_names>);

Assign each VM in I<@vm_names> to the specified I<$host> for
I<$reason>. I<host> is mutually exclusive with I<clear> and I<clear-all>
and one of these options is required.

Allowed options are:

=over 4

=item host => I<$host>

Assign each VM to I<$host> for I<$reason>.

=item clear => 1

Clear the assignment of I<$reason> for each VM.

=item clear-all => 1

Clear all assignments for each VM.

=item reason => I<$reason>

Specify the reason for the assignment. Defaults to C<migrate>.

=item score => I<$score>

Specify the score of the assignment. The higher the absolute value of
the score, the more weight it carries. Negative scores are effectively
bans.

=back


=item $z->vm_snapshot([I<\%opts>, ]I<@vm_names>);

Snapshot each VM in I<@vm_names>. Snapshotting a VM will save its
XML as well as issuing a snapshot to each of the attached disks. This
method will snapshot each VM where it is running (or assigned if not
running). The zhive-unison service (or some other service that
replicates /var/lib/zhive/shared/) is responsible for transfering
metadata on that host to other hypervisors.

Allowed options are:

=over 4

=item date => I<$date>

Specify the date for the snapshots, which is a L<ZHive::Date> object.

=item tag => I<$tag>

Specify the tag for the snapshots. Default is C<manual>.

=back


=item $z->vm_revert(I<\%opts>, I<@vm_names>);

Revert each VM in I<@vm_names> from a snapshot of the given I<tag>
and I<date>.

Allowed options are:

=over 4

=item destroy => 1

Destroy the VM prior to reverting. If not specified and the VM is running,
this method will throw.

=item date => I<$date>

Specify the date of the snapshot to revert from. I<$date> is a
L<ZHive::Date> object.

=item tag => I<$tag>

Specify the tag for the snapshot to revert from.

=item backup_date => I<$backup_date>

Specify the date to use for the backup snapshot prior to
reverting. I<$backup_date> is a L<ZHive::Date> object.

=item backup_tag => I<$backup_tag>

Specify the tag to use for the backup snapshot prior to
reverting. Defaults to C<reverted>.

=back


=item my $vm = $z->vm_add_from_snapshot(I<$snapshot>[, I<$new_name>[, I<@devices>]]);

Add a VM from a snapshot. If I<$new_name> is not specified, it will use
the name of the VM from the snapshot. This is useful if you are adding
a VM from a snapshot of a VM that was deleted.

I<@devices> is an array of L<ZHive::Device>::* objects. Each device
will be attached to the new VM after it is created.

I<$snapshot> is the exact name of a VM snapshot in the format C<YYYY-mm-dd_HH-MM-SS_tag_vm-name>.


=item my $vm = $z->vm_add(I<%opts>);

Add a new VM from a template using the provided parameters. The format of
I<%opts> is as follows: { type => I<type>, template => I<\%template_opts>,
drbd_disks => [ I<\%drbd_opts>, ... ], devices => [ <I\%dev_opts>,
... ] }.


=item $z->vm_delete(I<@vm_names>);

Delete each VM in I<@vm_names>. When a VM is deleted, its
disks and XML are snapshotted using a date of the current date
and a tag of C<deleted>. If a VM in I<@vm_names> is running,
it will be skipped. To recover a deleted VM, you can run
$z->vm_add_from_snapshot(I<date>_deleted_I<vm_name>


=item $z->vm_device_attach(I<$vm_name>, I<@devices>);

Attach each device in I<@devices> to the VM named I<$vm_name>. Each device
is a hash whose keys depend on the template being used. The template is
specified by the key I<type>.


=item $z->vm_device_detach(I<$vm_name>, I<$devtype>, I<@match_list>);

Given I<$devtype> and I<@match_list>, detach a device from I<$vm_name>. If
more than one device is matched, the method will throw. Note that
I<$devtype> can be undef. I<@match_list> is in the format
[I<dot_hash>=]I<value>. See the method get_dot_hash in
L<ZHive::Object::XML> for more information on the dot hash format.


=item $z->vm_device_media(I<$opts>, I<$vm_name>, [I<@match_list>]);

Insert or eject media from I<$vm_name>. Which device to insert into or
eject from is determined by I<@match_list>. I<@match_list> takes the
same format here as it does in vm_device_detach.

Valid options are:

=over 4

=item insert => C</path/to/device>

Insert the device specified by $opts-{insert} into I<$vm_name>. If
I<@match_list> is not specified, insert into the first available device.

=item eject => 1

Eject media from I<$vm_name>. If only one device has media in it,
I<@match_list> is not required.

=back


=item $z->vm_device_update(I<$opts>, I<$vm_name>, I<@match_filter>);

Update the device (selected by I<@match_filter>) attached to I<$vm_name>
using the information provided by I<$opts>.

Allowed options are:

=over 4

=item type => I<type>

Type of device (e.g. disk or interface) being updated. This is used in
conjunction with I<@match_filter> to determine the exact device to update.

=item updated => I<\@update_strings>

An array of dot.path=val strings used to updated a device.

=item delete => I<\@delete_strings>

An array of dot.path strings used to delete attributes of a device.

=item get_xml_only => 1

After making the changes to the devince's twig, return what would be
updated rather than issuing the update.

=item config_only => 1

Update the startup config of I<$vm_name> rather than both its running
and startup config.

=back


=item $z->vm_config(I<$opts>, I<$vm_name>);

Updated I<$vm_name>'s configuration.

Allowed options are:

=over 4

=item boot_order => I<boot_order>

Update the boot order to I<boot_order>. I<boot_order> is a comma separated
list of bootable devices. Any unique identifier in the dot.path=val format
can be used. The keywords 'cdrom', 'net', and 'disk may also be used.

=item vcpus_max => I<vcpus_max>

Updated the number of max VCPUS to I<vcpus_max>.

=item vcpus => I<vcpus>

Updated the number of VCPUS to I<vcpus>.

=item memory_max => I<memory_max>

Updated the maximum amount of memory to I<memory_max> MiB.

=item memory => I<memory>

Updated the amount of memory to I<memory> MiB.

=item config_only => 1

Update the startup config of I<$vm_name> rather than both its running
and startup config.

=back


=item $z->vm_manage(I<@vm_names>);

For each unmanaged VM in I<@vm_names>, set it to be managed by ZHive.


=item $z->vm_unmanage(I<@vm_names>);

For each managed VM in I<@vm_names>, set it to not be managed by
ZHive.


=item $z->vm_cleanup(I<@vm_names>);

For each VM in I<@vm_names>, clean up any failed states it may have.


=item my @vms = $z->vm_list([I<$opts>, ]I<@vm_names>);

Returns a list of L<ZHive::VM> objects filtered by the options and
list of VMs passed.

Allowed options are:

=over 4

=item started => 1

Only return L<ZHive::VM> objects if the VMs are started.

=item stopped => 1

Only return L<ZHive::VM> objects if the VMs are stopped.

=item notfailed => 1

Only return L<ZHive::VM> objects if th VMs are not in failed states.

=item failed => 1

Only return L<ZHive::VM> objects if th VMs are in failed states.

=item managed => 1

Only return L<ZHive::VM> objects if th VMs are managed.

=item unmanaged => 1

Only return L<ZHive::VM> objects if th VMs are not managed.

=back

=back


=head2 Locking Methods

=over 4

=item $z->semaphore_init();

Initialize all semaphores managed by ZHive

=back
