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

package ZHive;
use parent 'ZHive::Object';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Exception;
use ZHive::Common;
use ZHive::Config;
use ZHive::Corosync;
use ZHive::API::Request;
use ZHive::API::Client;
use ZHive::Date;
use ZHive::Device::Disk;
use ZHive::Device::Disk::DRBD;
use ZHive::Device::Disk::LVM;
use ZHive::Device::Disk::LVM::LV::Thinpool;
use ZHive::Device::Disk::ZVM::Thin;
use ZHive::Device::Disk::ZVM::ThinPool;
use ZHive::HV;
use ZHive::Lock;
use ZHive::Lock::DLM::Semaphore;
use ZHive::Pacemaker;
use ZHive::Pacemaker::CIB;
use ZHive::Pacemaker::Events;
use ZHive::VM;

use IO::Pty;
use IO::Socket::UNIX;
use IO::Select;
use POSIX qw(mkfifo :sys_wait_h);
use Sys::Virt;
use Sys::Hostname;
use File::Basename;
use File::Temp qw(tempfile);

use constant drbd_pcs_cache => ZHive::Config->paths->cache() . '/drbd-pacemaker-mapping';

our $libvirt_connection;
our $gpg_cleanup;
our $fifo;

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	my $self = bless(\%args, $class);

	return $self;
}

sub setup_varrun
{
	my $varrun = ZHive::Config->paths->varrun();
	if (! -d $varrun) {
		my ($login,$pass,$uid,$gid) = getpwnam(ZHive::Config->perms->user());

		mkdir($varrun, 0711);
		chown($uid, 0, $varrun);
	}

	return 1;
}

sub is_active
{
	system(qw/systemctl --quiet is-active zhive.service/);
	if (($? >> 8) == 0) {
		return 1;
	}

	return 0;
}

sub is_apid_active
{
	system(qw/systemctl --quiet is-active zhive-apid.service/);
	if (($? >> 8) == 0) {
		return 1;
	}

	return 0;
}


################################################################################
### Pool Methods ###############################################################
################################################################################

sub get_pools
{
	my ($self, @args) = @_;

	my @pools = (
		ZHive::Device::Disk::LVM::LV::Thinpool->list(@args),
		ZHive::Device::Disk::ZVM::ThinPool->list(@args)
	);

	if (! @pools) {
		$self->throw("Failed to find any thinpool.", data => \@args);
	}

	return @pools;
}

sub get_pool
{
	my ($self, $pool_path) = @_;

	$pool_path //= ZHive::Config->pool->default();

	$pool_path =~ s!^/dev/!!;
	$pool_path = "/dev/$pool_path";

	my @pools = $self->get_pools(path => [$pool_path]);
	if (@pools > 1) {
		$self->throw("More than one pool found. You must pass \$pool_name or configure pool:default in /etc/zhive/zhive.conf", data => \@pools);
	}

	return $pools[0];
}

sub add_pool
{
	my ($self, %args) = @_;

	if (! defined($args{vg})) {
		$self->throw("Missing required argument vg.");
	}

	if (! defined($args{poolsize})) {
		$self->throw("Missing required argument poolsize");
	}

	$args{type} //= 'lvm';
	$args{chunksize} //= '64k';

	my %allowed_types = (
		lvm => 1,
		zvm => 1
	);

	if (! $allowed_types{$args{type}}) {
		$self->throw("Unsupported type '$args{type}'");
	}

	if ($args{poolsize} =~ m/^\d+$/) {
		$args{poolsize} .= 'm';
	}
	if ($args{chunksize} =~ m/^\d+$/) {
		$args{chunksize} .= 'k';
	}
	if (defined($args{metasize}) && $args{metasize} =~ m/^\d+$/) {
		$args{metasize} .= 'm';
	}

	if (! defined($args{metasize})) {
		my $pool_size_t = convert_to_unit($args{poolsize}, 't');
		my $meta_size;
		if ($pool_size_t >= 16) {
			$meta_size = '16g';
		}
		else {
			$meta_size = (${pool_size_t} * 1.1) . "g";
		}

		$args{metasize} = $meta_size;
	}
	elsif ($args{metasize} !~ m!^[1-9][0-9.]*[bBkKmMgGtT]$!) {
		$self->throw("Malformed metasize: $args{metasize}");
	}

	if (! defined($args{poolname})) {
		my @pools = $self->get_pools();

		my %taken;
		foreach my $pool (@pools) {
			if ($pool->get_name() =~ m/^pool(\d+)$/) {
				$taken{$1} = 1;
			}
		}

		my $num = 0;
		while ($taken{$num}) {
			$num++;
		}

		$args{poolname} = "pool$num";
	}

	if ($args{poolname} !~ m!^[a-zA-Z0-9_.-]+$!) {
		$self->throw("Malformed poolname: $args{poolname}");
	}
	if ($args{poolsize} !~ m/^[1-9][0-9.]*[bBkKmMgGtT]$/) {
		$self->throw("Malformed poolsize: $args{poolsize}");
	}
	if ($args{chunksize} !~ m/^[1-9][0-9.]*[bBkKmMgGtT]$/) {
		$self->throw("Malformed chunksize: $args{chunksize}");
	}

	if (convert_to_unit($args{poolsize}, 't') > 15.81 && convert_to_unit($args{chunksize}, 'k') <= 64) {
		$self->throw("For thinpools larger than 15.81t, you must choose a chunk size larger than 64k.");
	}

	my $vg;
	if (ref($args{vg}) eq 'ZHive::Device::Disk::LVM::VG') {
		$vg = delete($args{vg});
	}
	else {
		$vg = ZHive::Device::Disk::LVM::VG->new(name => delete($args{vg}));
	}

	my @valid_pvs = $vg->get_pvs();

	if (defined($args{meta_pv})) {
		# Should match only 1 element.
		($args{meta_pv}) = grep { $args{meta_pv} eq $_->get_path() } @valid_pvs;
	}

	my @pv_objects;
	my @pvs = $args{pvs} ? @{ $args{pvs} } : ();
	delete($args{pvs});
	foreach my $pv (@pvs) {
		my $pv_path = ref($pv) ? $pv->get_path() : $pv;
		my $found = 0;
		foreach my $valid_pv (@valid_pvs) {
			if ($pv_path eq $valid_pv->get_path()) {
				push(@pv_objects, $valid_pv);
				$found = 1;
				last;
			}
		}
		if (! $found) {
			$self->throw("$pv is not a physical volume in " . $vg->get_name());
		}
	}

	my @meta_pvs;
	if ($args{meta_pv}) {
		push(@meta_pvs, $args{meta_pv});
	}
	else {
		@meta_pvs = @pvs;
	}

	my $pool_name = ($args{type} eq 'lvm') ? $args{poolname} : "$args{poolname}_data";
	my $data_lv = $vg->lvcreate(size => $args{poolsize}, name => $pool_name, pvs => \@pvs);
	my $meta_lv = $vg->lvcreate(size => $args{metasize}, name => "$args{poolname}_meta", pvs => \@meta_pvs);

	my $pool;
	if ($args{type} eq 'lvm') {
		$data_lv->lvconvert({
			type => 'thin-pool',
			poolmetadata => $meta_lv,
			chunksize => $args{chunksize},
			zero => 'n' 
		});

		$pool = ZHive::Device::Disk::LVM::LV::Thinpool->new(vg => $vg, name => $args{poolname});
	}
	elsif ($args{type} eq 'zvm') {
		$pool = ZHive::Device::Disk::ZVM::ThinPool->create(
			name => $args{poolname},
			chunksize => $args{chunksize},
			meta_vol => $meta_lv,
			data_vol => $data_lv
		);
	}

	return $pool;
}


################################################################################
### LV Methods #################################################################
################################################################################

sub lv_list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my $type = delete($opts->{type});
	$type //= 'all';
	$type = lc($type);
	_validate_list_type($type);

	my %filters = @args;
	_validate_list_filters(%filters);
	$opts->{validate_filters} = 0;

	my @lvs;

	if ($type eq 'all' || $type eq 'lvm') {
		push(@lvs, ZHive::Device::Disk::LVM::LV->list($opts, %filters));
	}

	if ($type eq 'all' || $type eq 'zvm') {
		push(@lvs, ZHive::Device::Disk::ZVM::Thin->list($opts, %filters));
	}

	return @lvs;
}

sub _validate_list_filters
{
	my %filters = @_;

	my %valid_filters = (
		name => 1,
		orphans => 1,
		path => 1,
		snap_date => 1,
		snap_date_max => 1,
		snap_date_min => 1,
		snap_name => 1,
		snap_tag => 1,
		pool => 1
	);

	foreach my $key (keys(%filters)) {
		if (! $valid_filters{$key}) {
			throw("Invalid list filter '$key'");
		}
	}

	return 1;
}

sub _validate_list_type
{
	my $type = shift;

	my %valid_types = (
		all => 1,
		lvm => 1,
		zvm => 1
	);

	if (! $valid_types{$type}) {
		throw("Invalid LV type '$type'");
	}

	return 1;
}


################################################################################
### Libvirt Methods ############################################################
################################################################################

sub libvirt
{
	my $reset = shift;

	my $uri = "qemu:///system";
	if (! defined($libvirt_connection)
			# Try calling something over the connection to verify that it
			# is alive. Note that is_alive() caches and cannot be trusted.
			|| ! eval { $libvirt_connection->get_node_security_model() }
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

	return () if ! @drbds;

	if ($opts->{local_only} && $opts->{remote_host}) {
		$self->throw("You cannot specify remote_host with local_only.");
	}

	if (! $opts->{from_snapshot} && ! $opts->{size}) {
		$self->throw("Missing required argument size (or specify from_snapshot).");
	}

	if ($opts->{encrypt}) {
		set_gpg_env();
	}

	my $local_host = hostname();
	my $remote_host = $opts->{remote_host};

	# Detect remote host if not specified.
	if (!defined($remote_host) && !$opts->{local_only}) {
		my @hvs = grep { $_->get_name() ne $local_host } ZHive::HV->list(name => ['@all']);

		if (@hvs == 1) {
			$remote_host = $hvs[0]->get_name();
		}
		elsif (@hvs > 1) {
			$self->throw("You must specify remote => <host> or local-only => 1");
		}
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

		my $req_local = ZHive::API::Request->new(host => $local_host);

		my ($req_remote);
		if ($remote_host) {
			$req_remote = ZHive::API::Request->new(host => $remote_host);
		}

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

			# Find the snapshot LV by name rather than through a specific
			# pool so the correct pool is used regardless of default.
			$snapshot_local = $req_local->add('ZHive::Device::Disk::LVM::LV::Thin')->list(lv_name => [$snapshot]);
			$ll_dev_local = $snapshot_local->snapshot(name => $name);

			if ($remote_host) {
				$snapshot_remote = $req_remote->add('ZHive::Device::Disk::LVM::LV::Thin')->list(lv_name => [$snapshot]);
				$ll_dev_remote = $snapshot_remote->snapshot(name => $name);
			}

		}
		else {
			my $pool_local = $req_local->add($self)->get_pool($opts->{local_pool});
			$ll_dev_local = $req_local->add($pool_local)->lvcreate(name => $name, size => $opts->{size});

			if ($remote_host) {
				my $pool_remote = $req_remote->add($self)->get_pool($opts->{remote_pool});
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

		try {
			$ll_dev_local = $req_local->result($ll_dev_local);
		};
		catch {
			undef($@);
			$self->throw("Could not find snapshot for $name from local request.");
		};
		try {
			$ll_dev_remote = $req_remote->result($ll_dev_remote) if $remote_host;
		};
		catch {
			undef($@);
			$self->throw("Could not find snapshot for $name from remote request.");
		};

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
				$drbd_local->new_current_uuid();

				$drbd_remote->waitfor(pdsk => 'UpToDate', disk => 'UpToDate', cstate => 'Connected');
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

		push(@drbd_devices, $drbd);

		push(@drbd_reqs, $drbd_req_local, $drbd_req_remote);
	}

	async_send_requests(@drbd_reqs);

	my @ret;
	if ($opts->{encrypt}) {
		foreach my $drbd (@drbd_devices) {
			push(@ret, ZHive::Device::Disk::DM::LUKS->format({ force => 1 }, $drbd));
		}
	}
	else {
		@ret = @drbd_devices;
	}

	return @ret;
}

sub drbd_import
{
	my ($self, @drbd_names) = @_;

	my $opts = {};
	if (ref($drbd_names[0]) eq 'HASH') {
		$opts = shift(@drbd_names);
	}

	return if ! @drbd_names;

	my $local_host = hostname();
	my $remote_host = $opts->{remote_host};

	if (defined($remote_host) && $remote_host eq $local_host) {
		$self->throw("The remote host that you specified is the same as localhost. Choose a different remote host.");
	}

	# Detect remote host if not specified.
	if (! defined($remote_host)) {
		my @hvs = grep { $_->get_name() ne $local_host } ZHive::HV->list(name => ['@all']);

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
	my $req_remote = ZHive::API::Request->new(host => $remote_host);
	my $drbd_list = $req_remote->add('ZHive::Device::Disk::DRBD')->list(name => \@drbd_names);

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

		my $ll_dev_local = $pool_local->get_lv_by_name($name);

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

sub drbd_clone
{
	my ($self, @drbd_names) = @_;

	my $opts = {};
	if (ref($drbd_names[0]) eq 'HASH') {
		$opts = shift(@drbd_names);
	}

	$opts->{tag} //= 'clone';

	my $source = shift(@drbd_names);
	my $drbd = ZHive::Device::Disk::DRBD->get_drbd_by_name($source);
	$self->throw("No such DRBD volume $source.") if not $drbd;

	# If no destinations are passed, clone as date_tag_name
	if (!@drbd_names) {
		push @drbd_names, ZHive::Device::Disk::_snapshot_name(%$opts, name => $source);
	}

	my @drbds;
	foreach my $dest (@drbd_names) {
		push(@drbds, $drbd->clone(%$opts, name => $dest));
	}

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

	my %lv_revert_opts = (
		snap_tag	=> $opts->{tag},
		snap_date	=> $opts->{date},
		backup_date	=> $opts->{backup_date},
		backup_tag	=> $opts->{backup_tag}
	);

	if (!defined($lv_revert_opts{snap_date})) {
		$self->throw("Missing required argument date");
	}

	if (!defined($lv_revert_opts{snap_tag})) {
		$self->throw("Missing required argument tag");
	}

	my $local_host = hostname();

	my $req_local = ZHive::API::Request->new(host => $local_host);
	my %req_remote;

	foreach my $drbd (@drbds) {
		my $name = $drbd->get_name();
		my $status = $drbd->status();

		$lv_revert_opts{backup_date} //= ZHive::Date->new();

		if (! $opts->{local_only} && $status->{cstate} !~ /Connected|Sync[ST]|Verify[ST]/) {
			$self->throw("Cannot revert $name because it is not connected.");
		}

		if ($status->{role} eq 'Primary' || (! $opts->{local_only} && $status->{peer} eq 'Primary')) {
			$self->throw("Cannot revert $name because it is primary.");
		}

		my $drbd_local = $req_local->add($drbd);
		my $ll_dev_local = $drbd_local->get_ll_dev();

		$drbd_local->down();

		$ll_dev_local->revert(%lv_revert_opts);

		$drbd_local->up_noconnect();
		$drbd_local->connect();

		my ($remote_host, $ll_dev_remote);
		if (! $opts->{local_only}) {
			$remote_host = $drbd->get_remote_hosts();
			$req_remote{$remote_host} //= ZHive::API::Request->new(host => $remote_host);

			my $drbd_remote = $req_remote{$remote_host}->add('ZHive::Device::Disk::DRBD')->get_drbd_by_name($name);
			$drbd_remote->down();

			$ll_dev_remote = $drbd_remote->get_ll_dev();

			$ll_dev_remote->revert(%lv_revert_opts);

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
			if (! $req_local->has_result($ll_dev_local) || ! defined($req_local->result($ll_dev_local))) {
				$self->throw("Unable to find lower level device for $name");
			}

			if (! $opts->{local_only}) {
				my $req_remote = $req_remote{$remote_host};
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
		if (! ref($drbd)) {
			$drbd = ZHive::Device::Disk::DRBD->new(name => $drbd);
		}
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
### GPG Methods ################################################################
################################################################################

sub set_gpg_env
{
	my @version = _gpg_agent_version();
	# GnuPG prior to 2.1 used GPG_AGENT_INFO, but 2.1 and on do not.
	# https://www.gnupg.org/documentation/manuals/gnupg/GPG-Configuration.html
	if (($version[0] == 2 && $version[1] >= 1) || $version[0] > 2) {
		return 1;
	}

	my $daemon_file = ZHive::Config->gpg->daemon_file();

	if (! -e $daemon_file) {
		throw("No daemon file found. Is the GPG agent running?");
	}

	my $daemon_info;
	if (open(my $fh, '<', $daemon_file)) {
		$daemon_info = <$fh>;
		close($fh);

		if (defined($daemon_info) && $daemon_info =~ m!(GPG_AGENT_INFO)=([^;]+);!) {
			$ENV{$1} = $2;
		}
		else {
			throw("Failed to get GPG_AGENT_INFO");
		}
	}

	my @vars = split(':', $ENV{GPG_AGENT_INFO});
	$ENV{GPG_AGENT_PID} = $vars[1];

	return 1;
}

sub gpg_is_unlocked
{
	if (_gpg_is_keyless()) {
		return 1;
	}
	if (_gpg_agent_is_running()) {
		my $keyinfo = _gpg_get_keyinfo();

		if ($keyinfo->{CACHED} eq '1') {
			return 1;
		}
	}

	return 0;
}

sub gpg_lock
{
	my $pid = _get_gpg_pid();

	unlink(ZHive::Config->gpg->daemon_file());

	if ($pid) {
		kill(15, $pid);
	}
}

sub gpg_unlock
{
	local $SIG{INT} = sub {
		_gpg_cleanup();
	};

	if (gpg_is_unlocked()) {
		return 1;
	}

	require IO::Handle::Record;
	require Term::ReadKey;

	my %opts = @_;

	my $daemon_file = ZHive::Config->gpg->daemon_file();
	my $gpg_user = ZHive::Config->gpg->default_user();
	my $pinentry = ZHive::Config->gpg->pinentry();
	my $varrun = ZHive::Config->paths->varrun();

	# If ZHive hasn't started yet, $varrun will not have been setup yet,
	# so make sure it gets setup.
	setup_varrun();

	my $default_cache_ttl = 3600*24*365*10;
	my $max_cache_ttl = 3600*24*365*10;

	$gpg_cleanup = 1;

	my $pty = new IO::Pty;
	my $slave = $pty->slave();

	my $tty = $pty->ttyname();
	$tty =~ tr!/!-!;

	$fifo = "$varrun/pinentry-$tty";
	unlink($fifo);
	if (! mkfifo($fifo, 0700)) {
		throw("$fifo: $!");
	}

	unlink("$varrun/pinentry-$tty");
	my $server = IO::Socket::UNIX->new(
		Type => SOCK_STREAM(),
		Local => "$varrun/pinentry-$tty",
		Listen => 1
	) or die $!;

	my $s = IO::Select->new();
	$s->add($server);
	
	print "Enter password: ";
	Term::ReadKey::ReadMode('noecho');
	my $password = Term::ReadKey::ReadLine(0);
	chomp($password);
	Term::ReadKey::ReadMode('restore');
	print "\n";

	my ($fh, $out, $err);
	if (! _gpg_agent_is_running()) {
		popen3([ 'gpg-agent',
			'--pinentry-program', $pinentry,
			'--default-cache-ttl', $default_cache_ttl,
			'--max-cache-ttl', $max_cache_ttl,
			'--daemon' ], undef, \$out, \$err);

		if ($err) {
			throw($err);
		}

		# gpg-agent does not return environment variables 2.1 and later
		if ($out) {
			if (! open($fh, '>', $daemon_file)) {
				throw("Failed to open $daemon_file: $!");
			}

			print $fh $out;
			close($fh);
		}
		undef($out);
		undef($err);
	}

	set_gpg_env();

	my $file;
	($fh, $file) = tempfile();
	close($fh);

	popen3(['gpg', '-e', '-u', $gpg_user, '-r', $gpg_user, $file], undef, \$out, \$err);
	if ($err) {
		throw($err);
	}

	my $child = fork();
	if ($child == 0) {
		$pty->close();

		STDOUT->fdopen($slave,'>') || die $!;
		STDIN->fdopen($slave,'<') || die $!;
		STDERR->fdopen(\*STDOUT,'>') || die $!;

		POSIX::setsid();
		$pty->make_slave_controlling_terminal();

		exec('gpg', '--quiet', '--decrypt', '--no-tty', "$file.gpg");
	}

	$pty->close_slave();
	$s->add($pty);

	my $client;

	while (waitpid($child, WNOHANG) != $child) {
		IO::Select->select($s, $s, $s, 1);
		my @readers = $s->can_read(0);
		foreach $fh (@readers) {
			if (defined($server) && $fh eq $server) {
				$client = $server->accept();
				$s->add($client);
			}
			elsif (defined($client) && $fh eq $client) {
				my $line = <$fh>;
				if (! defined($line)) {
					$s->remove($client);
					close($client);
				}
				else {
					chomp($line);
					print STDERR "$line\n";
					if ($line =~ m!^(Invalid|Bad) [Pp]assphrase!) {
						open(my $tty, '>', '/dev/tty')
							or die "Failed to open TTY";

						print $tty "Enter password: ";
						Term::ReadKey::ReadMode('noecho');
						$password = Term::ReadKey::ReadLine(0);
						chomp($password);
						Term::ReadKey::ReadMode('restore');
						print $tty "\n";
						close($tty);
					}
				}
			}
			elsif ($fh eq $pty) {
				my $line = <$fh>;
			}
			elsif (! defined($fh)) {
				throw("FH is undefined");
			}
		}

		$s->remove($pty);
		my @writers = $s->can_write(0);
		$s->add($pty);

		foreach my $fh (@writers) {
			if (defined($client) && $fh eq $client && defined($password)) {
				my ($pid, $uid, $gid) = $client->peercred();

				my $parent_pid = getppid_other($pid);
				my $gpg_agent_pid = _get_gpg_pid();
				if ($parent_pid != $gpg_agent_pid) {
					throw("GPG agent PID mismatch: $parent_pid should be $gpg_agent_pid");
				}

				print $client "$password\n";
				undef($password);
			}
		}
	}

	my $exit = $? >> 8;

	close($server) if defined $server;
	close($client) if defined $client;

	unlink($file);
	unlink("$file.gpg");

	if ($exit > 0) {
		_gpg_cleanup();
		throw("Failed to unlock GPG");
	}

	$gpg_cleanup = 0;

	# Run cleanup in the background; the GPG agent is unlocked and the
	# caller does not need the result.
	my $pid = fork();
	if ($pid == 0) {
		ZHive->vm_cleanup('@all');
		POSIX::_exit(0);
	}

	return 1;
}

# We need to separate gpg_is_unlocked() and _gpg_agent_is_running()
# because if the agent is running but the key is not cached, we want
# to cache the key, but we do not want to start a new agent.
sub _gpg_agent_is_running
{
	my $pid = _get_gpg_pid();

	return 0 unless $pid;
	return kill(0, $pid) ? 1 : 0;
}

sub _gpg_is_keyless
{
	my $keyless = ZHive::Config->gpg->keyless();
	if (defined($keyless) && ($keyless eq 'true' || $keyless eq 'True' || $keyless == 1)) {
		return 1;
	}

	return 0;
}

sub _get_gpg_pid
{
	my $out = popen3(['gpg-connect-agent', 'getinfo pid', '/bye']);
	$out //= '';
	chomp($out);

	foreach my $line (split("\n", $out)) {
		if ($line =~ m!^D\s+(\d+)$!) {
			return $1;
		}
	}

	return undef;
}

sub _gpg_get_keyinfo
{
	my $keygrip = _gpg_get_keygrip();

	my $out = popen3(['gpg-connect-agent', "keyinfo $keygrip", '/bye']);
	chomp($out);

	my ($info_line) = split("\n", $out);
	my @info = split(' ', $info_line);

	# Example keyinfo line
	# S KEYINFO XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX D - - 1 P - - -
	# See `gpg-connect-agent 'help keyinfo' /bye` for more information
	my $info = {
		TYPE		=> $info[3],
		SERIALNO	=> $info[4],
		IDSTR		=> $info[5],
		CACHED		=> $info[6],
		PROTECTION	=> $info[7],
		FPR			=> $info[8],
		TTL			=> $info[9],
		FLAGS		=> $info[10]
	};

	return $info;
}

sub _gpg_get_keygrip
{
	my $user = shift;
	$user //= ZHive::Config->gpg->default_user();

	if (! defined($user)) {
		throw("No user provided, cannot get keygrip");
	}

	my $out = popen3([qw/gpg --with-keygrip -k/, $user]);
	$out //= '';
	chomp($out);

	my $name_found = 0;
	foreach my $line (split("\n", $out)) {
		if ($line =~ m!$user!) {
			$name_found = 1;
			next;
		}

		if ($name_found && $line =~ m!^\s*Keygrip = (\w+)$!) {
			return $1;
		}
	}
	
	throw("Could not find keygrip for $user");
}

sub _gpg_agent_version
{
	my $o = popen('gpg-agent', '--version');
	if ($o =~ m!^gpg-agent \(GnuPG\) (\d+)\.(\d+)\.(\d+)!) {
		return ($1, $2, $3);
	}

	return ();
}

sub _gpg_cleanup
{
	if ($gpg_cleanup) {
		if (defined($fifo) && -e $fifo) {
			unlink($fifo);
		}
		gpg_lock();
	}
}


################################################################################
### Corosync Methods ###########################################################
################################################################################

sub update_corosync_all
{
	my ($self, $hash) = @_;

	my @hvs = ZHive::HV->list(name => ['@all']);
	my %requests;

	foreach my $hv (@hvs) {
		my $hostname = $hv->get_name();

		# If the host is not online, update authkeys the next time it comes online.
		if (! $hv->{hv_online}) {
			# TODO: Should update_authkeys be a JSON to accomodate multiple hosts?
			ZHive::Pacemaker->pcs(qw/property set/, "update_authkeys=$hostname", "--force");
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

	my @hvs = ZHive::HV->list(name => ['@all']);
	foreach my $hv (@hvs) {
		my $attrs = $hv->get_attributes();

		my $api_pubkey = $attrs->{api_pubkey};
		if (defined($api_pubkey)) {
			push(@api_pubkeys, $api_pubkey);
		}

		my $zhive_pubkey = $attrs->{zhive_pubkey};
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

	my @vms = ZHive::VM->list(name => \@vm_names, active => ['false'], managed => ['true']);

	if (!@vms) {
		$self->throw("No stopped or managed VMs found for the given names. Make sure they are running and managed.");
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	my $status = ZHive::VM::status();
	foreach my $vm (@vms) {
		$vm->cleanup(cib => $cib) if ($status->{$vm->get_name()}->{failed} eq 'true');
		$vm->enable(cib => $cib);
	}

	#my $events = ZHive::Pacemaker::Events->new();

	eval { $cib->commit() };

	return 1 if ($opts->{nowait});

	my %vms = map { $_->get_name() => 1 } @vms;
	my @failed_vms;

	do {
		@vms = ZHive::VM->list(name => [ keys(%vms) ]);
		foreach my $vm (@vms) {
			my $vmname = $vm->get_name();
			my $status = $vm->status();
			if ($status->{failed} eq 'true') {
				push(@failed_vms, $vm);
				delete($vms{$vmname});
			}
			elsif ($status->{active} eq 'true') {
				delete($vms{$vmname});
			}
		}

		# TODO: Refactor this to use events. The issue right now is that if a VM
		# is being started on a different node, its events will not show up here.
		sleep 1;
	} while (keys(%vms));

	$status = ZHive::VM::status();

	# If any VMs failed, disable them:
	foreach my $vm (@failed_vms) {
		$vm->disable();
	}

	if (@failed_vms) {
		$self->throw("The following VM(s) failed to start (see vm-cleanup(8)): \n" .
			join(' ', map { $_->get_name() . ": " . $status->{$_->get_name()}->{failure_reason} . "\n" } @failed_vms));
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

	my @vms = ZHive::VM->list(name => \@vm_names, active => ['true']);
	if (! @vms) {
		$self->throw("No active VM(s) exist with the provided name(s).");
	}

	@vms = ZHive::VM->list(name => \@vm_names, active => ['true'], failed => ['false'], managed => ['true']);
	if (! @vms) {
		$self->throw("Cannot stop VM(s) if they are failed or unmanaged. See vm-cleanup(8) or vm-manage(8).");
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
		@vms = ZHive::VM->list(name => [ keys(%vms) ]);
		foreach my $vm (@vms) {
			my $vmname = $vm->get_name();
			my $status = $vm->status();
			if ($status->{active} eq 'false') {
				delete($vms{$vmname});
			}
			elsif ($status->{failed} eq 'true') {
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

	my @vms = ZHive::VM->list(name => \@vm_names, active => ['true']);
	my $vm_status = ZHive::VM::status();

	# Capture original running locations before any CIB changes so that after a
	# migration failure we can verify and restore to the correct host.
	my %original_nodes = map { $_->get_name() => $vm_status->{$_->get_name()}->{node} } @vms;

	if (!@vms) {
		$self->throw("No running VMs found in a clean state for the given name(s). Make sure that the VM(s) are not failed or unmanaged");
	}

	if (defined($opts->{host})) {
		@vms = grep { $vm_status->{$_->get_name()}->{assigned_node} ne $opts->{host} } @vms;
	}

	if (!@vms) {
		$self->throw("All specified VMs are already assigned to $opts->{host}.");
	}

	my @hvs;
	if (defined($opts->{host})) {
		@hvs = ZHive::HV->list(online => ['true'], name => [$opts->{host}]);

		if (!@hvs) {
			$self->throw("Host '$opts->{host}' is not online or does not exist.");
		}
	}
	else {
		@hvs = ZHive::HV->list(online => ['true'], name => ['@all']);
	}

	my $cib = ZHive::Pacemaker::CIB->new();

	@vms = grep {
		my $allow_migrate = $_->get_pcs_attr(type => 'meta', key => 'allow-migrate');
		if (defined($allow_migrate) && ($allow_migrate eq 'false' || $allow_migrate eq '0')) {
			warn "Skipping " . $_->get_name() . ": allow-migrate=$allow_migrate.\n";
			0;
		}
		else {
			1;
		}
	} @vms;

	my %vm_assignments;
	foreach my $vm (@vms) {
		my $vmname = $vm->get_name();
		my @disks = $vm->get_disks();

		foreach my $disk (@disks) {
			my $diskname = $disk->get_name();

			my $drbd_remote;
			my $assigned_node = $vm_status->{$vmname}->{assigned_node};
			my @drbd_remotes = defined($assigned_node)
				? grep { $_ ne $assigned_node } $disk->get_hosts()
				: ($disk->get_hosts());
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

			# When the target host is explicit and verified, use it directly so
			# multi-disk consistency is not sensitive to DRBD peer-list ordering.
			$drbd_remote = $opts->{host} if defined($opts->{host});

			if (! defined($vm_assignments{$vmname})) {
				$vm_assignments{$vmname} = $drbd_remote;
			}
			elsif ($vm_assignments{$vmname} ne $drbd_remote) {
				$self->throw("DRBD $diskname attached to $vmname has a peer of $drbd_remote which is different from $vm_assignments{$vmname} as configured by other attached DRBDs!");
			}
		}

		$vm_assignments{$vmname} //= $opts->{host};
		if (!defined($vm_assignments{$vmname})) {
			my @remote_hvs = map { $_->get_name() }
				grep { $_->get_name() ne $vm_status->{$vmname}->{assigned_node} } @hvs;
			if (@remote_hvs > 1) {
				$self->throw("Cannot detect migrate destination for $vmname, you must specify host.");
			}
			else {
				$vm_assignments{$vmname} = $remote_hvs[0];
			}
		}

		$vm->assign(host => $vm_assignments{$vmname}, cib => $cib);
	}

	# Verify API accessibility on each target host before committing. An
	# inaccessible API causes a Pacemaker probe timeout of up to 5 minutes.
	my %target_names = map { $vm_assignments{$_} => 1 } keys %vm_assignments;
	foreach my $target_name (keys %target_names) {
		my ($target_hv) = grep { $_->get_name() eq $target_name } @hvs;
		if ($target_hv && ! $target_hv->api_is_accessible()) {
			$self->throw("API on target host '$target_name' is not accessible; cannot migrate");
		}
	}

	# We must have the events connection open before committing or the event might
	# show up before we "waitfor" it.
	my $events = ZHive::Pacemaker::Events->new();

	eval { $cib->commit() };

	return 1 if ($opts->{nowait});

	my %vms = map { $_->get_name() => 1 } @vms;
	my @failed_vms;
	my %migrated_vms;

	do {
		@vms = ZHive::VM->list(name => [ keys(%vms) ], active => ['true']);
		$vm_status = ZHive::VM::status();
		foreach my $vm (@vms) {
			my $vmname   = $vm->get_name();
			my $assigned = $vm_status->{$vmname}->{assigned_node} // '';
			$vm->{_status} = $vm_status->{$vmname};

			if ($assigned && $vm_status->{$vmname}->{node} eq $assigned) {
				$migrated_vms{$vmname} = 1;
				delete($vms{$vmname});
			}
			elsif ($vm_status->{$vmname}->{failed} eq 'true') {
				push(@failed_vms, $vm);
				delete($vms{$vmname});
			}
		}

		my %waitfor_vms = %vms;
		while (keys(%waitfor_vms)) {
			my $event = $events->waitfor({timeout => 5}, alert_rsc => \%waitfor_vms, alert_task => '(migrate_(to|from)|stop)');

			# Timeout: re-check status in outer loop
			if (!defined($event)) {
				last;
			}

			my $rsc = $event->{alert_rsc};
			if ($rsc) {
				delete($waitfor_vms{$rsc});
			}
		}
	} while (keys(%vms));

	# Verify each VM actually reached its intended target. A failed migrate_to
	# may cause Pacemaker to clear the location constraint and keep the VM on
	# the source, satisfying node==assigned_node without recording a failure.
	# VMs that are not running anywhere (empty node) are also treated as failed.
	$vm_status = ZHive::VM::status();
	my %already_failed = map { $_->get_name() => 1 } @failed_vms;
	foreach my $vmname (keys %vm_assignments) {
		next if $already_failed{$vmname};
		next if $migrated_vms{$vmname};
		my $status = $vm_status->{$vmname};
		next unless defined($status);
		my $current_node = $status->{node} // '';
		if ($current_node ne $vm_assignments{$vmname}) {
			my ($vm_obj) = ZHive::VM->list(name => [$vmname]);
			next unless defined($vm_obj);
			$vm_obj->{_status} = $status;
			push(@failed_vms, $vm_obj);
		}
	}

	# Clean up leftover Pacemaker failure state from the failed migration.
	# When restore_on_failure is set, also reassign each VM back to its
	# original node. A fresh CIB is used so the epoch reflects the
	# post-failure CIB state rather than the pre-migration snapshot in $cib.
	foreach my $vm (@failed_vms) {
		my $vmname = $vm->get_name();
		if ($opts->{restore_on_failure}) {
			my $assign_to    = $original_nodes{$vmname};
			my $recovery_cib = ZHive::Pacemaker::CIB->new();
			$vm->assign(host => $assign_to, cib => $recovery_cib) if $assign_to;
			$vm->cleanup(cib => $recovery_cib);
			eval { $recovery_cib->commit() };
		}
		else {
			$vm->cleanup();
		}
	}

	if (@failed_vms) {
		$self->throw("The following VM(s) failed to migrate: " . join(', ', map {
			my $reason = $_->{_status}->{failure_reason};
			$reason ? $_->get_name() . " ($reason)" : $_->get_name()
		} @failed_vms), data => \@failed_vms);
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

	my @vms = ZHive::VM->list(name => \@vm_names);

	if (!@vms) {
		$self->throw("No VMs found for the given names.");
	}

	# If the assignment is to be cleared, make sure there is an
	# assignment to be cleared before getting a cluster lock.
	if ($opts->{clear}) {
		my $proceed = 0;
		foreach my $vm (@vms) {
			my $assignments = $vm->get_assignments();
			foreach my $h (keys(%$assignments)) {
				if ($assignments->{$h}->{$opts->{reason}}) {
					$proceed = 1;
					last;
				}
			}
			last if $proceed;
		}

		return 0 unless $proceed;
	}


	if (defined($opts->{host})) {
		my @hvs = ZHive::HV->list(name => [$opts->{host}]);

		if (!@hvs) {
			$self->throw("Host '$opts->{host}' is not a member of the cluster.");
		}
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

	my @vms = ZHive::VM->list(name => \@vm_names);
	my $vm_status = ZHive::VM::status();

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
		if ($vm_status->{$vm_name}->{active} eq 'true') {
			$location = $vm_status->{$vm_name}->{node};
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

	my (@return, @exceptions);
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

	my @exceptions;
	foreach my $snap_name (@vm_snapshot_names) {
		my $snap;
		if (ref($snap_name) eq 'ZHive::VM::Snapshot') {
			$snap = $snap_name;
		}
		else {
			$snap = ZHive::VM::Snapshot->get_snapshot($snap_name);
		}

		try {
			$snap->delete();
		};
		catch {
			push(@exceptions, $@);
			undef($@);
		};
	}

	if (@exceptions) {
		$self->throw("One or more snapshot failed to delete.", exception_list => \@exceptions);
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
			@h{qw/date tag name/} = ZHive::Device::Disk::_snapshot_name_parse($_);
			($h{name} => \%h)
		} @revert_to_names;

	@vm_names = grep { ! /_/ } @vm_names;
	my @vms = ZHive::VM->list(name => [ @vm_names, keys(%revert_to_vms) ]);

	if ($opts->{destroy}) {
		my @running = ZHive::VM->list(name => [ map { $_->get_name() } @vms ], active => ['true']);
		$self->vm_stop({ destroy => 1 }, map { $_->get_name() } @running) if @running;
	}

	if (!@vms) {
		$self->throw("No VMs found for the given names.");
	}

	if (@vm_names && !defined($opts->{date})) {
		$self->throw("Date must be specified.");
	}

	my $vm_status = ZHive::VM::status();
	foreach my $vm (@vms) {
		my $vm_name = $vm->get_name();

		if ($vm_status->{$vm_name}->{active} eq 'true') {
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

		my $snap = ZHive::VM::Snapshot->new(%revert_opts, name => $vm->get_name());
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

		if ($vm_status->{$vm_name}->{active} eq 'true') {
			$vm->enable();
		}
	}

	return 1;
}

# Delete cloned DRBD devices and their associated LUKS config files.
# Accepts DRBD or LUKS device objects; errors during deletion are suppressed
# so that all devices are attempted regardless of individual failures.
sub _cleanup_cloned_devs
{
	my ($self, @devs) = @_;

	my $config_dir = ZHive::Config->paths->gpg->config_dir();

	foreach my $dev (@devs) {
		my $drbd;
		if (ref($dev) eq 'ZHive::Device::Disk::DM::LUKS') {
			$drbd = $dev->get_ll_dev();
			unlink("$config_dir/" . $drbd->get_name() . ".json");
		}
		else {
			$drbd = $dev;
		}

		eval { $drbd->delete() };
	}
}

# TODO: Come up with a way to get disks from XML
sub vm_add_from_snapshot
{
	my ($self, $snapshot, $new_name, @devices) = @_;

	my $snap = ZHive::VM::Snapshot->get_snapshot($snapshot);

	my $vmname = $snap->get_name();

	$new_name //= $vmname;
	if (ZHive::VM->get_vm_by_name($new_name)) {
		$self->throw("$new_name already exists. aborting.");
	}

	my @interfaces = $snap->find_devices('interface');
	foreach my $iface (@interfaces) {
		$iface->delete_mac();
	}

	my @snap_disks = $snap->get_disks();

	my @new_drbds = $self->_vm_clone_disks_from_snapshot(snapshot => $snap, new_name => $new_name);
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

	$snap->set_name($new_name);
	$snap->delete_uuid();

	try {
		return ZHive::VM->import_xml($snap->get_twig(), @devices);
	};
	catch {
		$self->_cleanup_cloned_devs(@new_drbds);
		die $@;
	};
}

sub _vm_clone_disks_from_snapshot
{
	my ($self, %opts) = @_;

	my @drbd_disks = $opts{snapshot}->get_drbd_disks();
	my @disks = $opts{snapshot}->get_disks();
	my $old_name = $opts{snapshot}->get_name();
	my $date = $opts{snapshot}->snapshot_date();
	my $tag = $opts{snapshot}->snapshot_tag();

	if (scalar(@drbd_disks) != scalar(@disks)) {
		$self->throw("Failed to snapshot " . $opts{snapshot}->get_name() . ": Not all disks are DRBDs.");
	}

	my %taken_suffix;
	my %ordered_disks;
	foreach my $disk (@disks) {
		my $name = $disk->get_name();
		my $suffix;
		if ($name =~ m!^${old_name}_(\d+)(-luks)?$!) {
			$suffix = $1;
			$taken_suffix{$suffix} = 1;
		}

		my $address = $disk->{twig}->first_child('address');
		my $order = $address->att('controller') . $address->att('bus') . $address->att('target') . $address->att('unit');

		$ordered_disks{$order} = {
			obj => $disk,
			defined($suffix) ? (suffix => $suffix) : ()
		}
	}

	my @names;
	my @is_luks;
	my $i = 0;
	foreach my $key (sort(keys(%ordered_disks))) {
		my $disk = $ordered_disks{$key}->{obj};

		push(@is_luks, ref($disk) eq 'ZHive::Device::Disk::DM::LUKS');

		my $name = ZHive::Device::Disk::_snapshot_name(
			name => $disk->get_name(),
			tag => $tag,
			date => $date)
		. ":$opts{new_name}_$i";

		push(@names, $name);

		$i++;
	}

	my @new_devs = $self->drbd_add({ from_snapshot => 1 }, @names);

	# Clone LUKS configuration for encrypted disks so the cloned VM
	# uses the same encryption key and opens as a LUKS volume.
	for (my $j = 0; $j < @new_devs; $j++) {
		if ($is_luks[$j]) {
			try {
				ZHive::Device::Disk::DM::LUKS::_write_conf($new_devs[$j]->get_path());
				$new_devs[$j] = ZHive::Device::Disk::DM::LUKS->new(ll_dev => $new_devs[$j]);
			};
			catch {
				$self->_cleanup_cloned_devs(@new_devs);
				die $@;
			};
		}
	}

	return @new_devs;
}

sub vm_add
{
	my ($self, %vm) = @_;

	$vm{type} //= 'kvm';

	# First see if any disks are to be encrypted so we can fail
	# early if gpg-agent is not running.
	foreach my $d (@{ $vm{drbd_disks} }) {
		if ($d->{encrypt}) {
			ZHive::set_gpg_env();
			last;
		}
	}

	my $xml = ZHive::Template::parse_template('emulators', $vm{type}, %{ $vm{template} });

	my @devices = @{ $vm{devices} };

	my $num = 0;
	foreach my $drbd_orig (@{ $vm{drbd_disks} }) {
		my %drbd = %$drbd_orig;
		my $drbd_name = $drbd{name};
		$drbd_name //= $vm{template}->{name} . "_$num";

		my $drbd_add_opts = {
			size => $drbd{size},
			encrypt => $drbd{encrypt}
		};

		my ($drbd_obj) = $self->drbd_add($drbd_add_opts, $drbd_name);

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
		delete($drbd{encrypt});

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

	my @vms = ZHive::VM->list(name => \@vm_names, active => ['false']);

	if (!@vms) {
		$self->throw("No stopped VMs found for the given names.");
	}

	my @hvs = ZHive::HV->list(name => ['@all'], online => ['true']);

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
			exception_list => \@exceptions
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

	if (! defined($vm_name)) {
		$self->throw("Missing arguments");
	}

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

	my $vm = ZHive::VM->get_vm_by_name($vm_name);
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

	my $vm = ZHive::VM->get_vm_by_name($vm_name);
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

	my $vm = ZHive::VM->get_vm_by_name($vm_name);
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

	my @vms = ZHive::VM->list(name => \@vm_names, managed => ['false']);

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

	my @vms = ZHive::VM->list({ validate_filters => 1 }, name => \@vm_names, managed => ['true']);

	return 1 if ! @vms;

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

	return 0 if ! @vm_names;

	my @vms = ZHive::VM->list({ validate_filters => 1 }, name => \@vm_names, failed => ['true']);

	return 1 if ! @vms;

	$opts->{cib} //= ZHive::Pacemaker::CIB->new();

	foreach my $vm (@vms) {
		$vm->cleanup(%$opts);
	}

	eval { $opts->{cib}->commit() };

	return 1;
}


sub get_orphans
{
	my ($opts, $lvs, $vm_snapshots) = @_;

	if ($opts->{lv_snapshot_orphans}) {
		return _get_lv_snapshot_orphans($lvs, $vm_snapshots);
	}
	elsif ($opts->{vm_snapshot_orphans}) {
		return _get_vm_snapshot_orphans($lvs, $vm_snapshots);
	}
	else {
		throw("You must specify either lv_snapshot_orphans or vm_snapshot_orphans");
	}
}

sub _get_lv_snapshot_orphans
{
	my ($lvs, $vm_snapshots) = @_;

	my @orphans;

	my %lvs = map { $_->get_name() => $_ } grep { $_->get_name() =~ m!^\d{4}(-\d{2}){2}! } @$lvs;

	my %vm_snapshot_disks;
	foreach my $snap (@$vm_snapshots) {
		my $date = $snap->snapshot_date();
		my $tag = $snap->snapshot_tag();
		my $disks = $snap->get_disk_hosts();

		my @disks = map { $_ =~ s!^.*/!!g; $_ =~ s!-luks$!!; $_ } keys(%$disks);
		foreach my $disk (@disks) {
			$vm_snapshot_disks{"${date}_${tag}_${disk}"} = 1;
		}
	}

	foreach my $lv (keys(%lvs)) {
		if (! $vm_snapshot_disks{$lv}) {
			push(@orphans, $lvs{$lv});
		}
	}

	return @orphans;
}

sub _get_vm_snapshot_orphans
{
	my ($lvs, $vm_snapshots) = @_;

	my @orphans;

	my %lvs = map { $_->get_name() => 1 } @$lvs;
	foreach my $snap (@$vm_snapshots) {
		my $date = $snap->snapshot_date();
		my $tag = $snap->snapshot_tag();
		my $disks = $snap->get_disk_hosts();
		my @disks = map { my $d = $_; $d =~ s!^.*/!!; $d =~ s!-luks$!!; "${date}_${tag}_${d}" } keys(%$disks);

		foreach my $disk (@disks) {
			if (! $lvs{$disk}) {
				push(@orphans, $snap);
				last;
			}
		}
	}

	return @orphans;
}


################################################################################
### Class Internal Methods #####################################################
################################################################################

# This is a slow operation because it does a dumpxml for all local and remote VMs
# in order to find all disks attached to all VMs to generate a cache.
sub _map_drbd_to_pcs
{
	my $self = shift;

	my (%requests, %drbds, %vm_reqs);
	foreach my $vm (ZHive::VM->list(name => ['@all'])) {
		my $attr = $vm->get_pcs_attr(type => 'meta', key => 'config_last_updated');

		my ($hv, $update_time) = split (/,/, $attr) if defined $attr;
		my $vm_status = $vm->status();
		$hv //= $vm_status->{node};
		$hv = $vm_status->{assigned_node} if ((! defined($hv)) || $hv eq '');
		$hv = hostname() if ((! defined($hv)) || $hv eq '');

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
		Warn("Exceptions found while processing _map_drbd_to_pcs ^", exception_list => \@exceptions);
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

    my @pools = $z->get_pools();


=head2 Parent

L<ZHive::Object>


=head2 General Methods

=over 4

=item ZHive::setup_varrun();

Setups up ZHive::Config->paths->varrun(). Starting the ZHive service
calls this, but in the event that you need it setup before starting ZHive,
run this method first.


=item ZHive::is_active();

Returns 1 if ZHive is active, otherwise returns 0.


=item ZHive::is_apid_active();

Returns 1 if the ZHive API daemon (zhive-apid.service) is active, otherwise
returns 0.

=back


=head2 Pool Methods

=over 4

=item my @pools = $z->get_pools(I<@args>);

Returns the results of ZHive::Device::Disk::LVM::LV::Thinpool->list(@args)
and ZHive::Device::Disk::ZVM::ThinPool->list(@args). See
L<ZHive::Device::Disk::LVM::LV::Thinpool> and
L<ZHive::Device::Disk::ZVM::ThinPool> for more information.

=item my $pool = $z->get_pool(I<$path>);

Returns a L<ZHive::Device::Disk::LVM::LV::Thinpool> or
L<ZHive::Device::Disk::ZVM::ThinPool> object given the provided
path. Throws if more than one pool is found. You may define a default
pool in /etc/zhive/zhive.conf, in which case you can exclude the I<$path>
argument to get the default pool.

I<$pool> is optional can be a full path, <pool>/<name>, a regular
expression, or a group. You can also negate the argument by prepending
'^'.


=item my $pool = $z->add_pool(I<%opts>);

Create a new thinpool object. Returns either
a L<ZHive::Device::Disk::ZVM::ThinPool> or
L<ZHive::Device::Disk::LVM::LV::Thinpool> depending on the specified type.

Required Options:

=over 4

=item B<poolsize> I<size>[bskmgtpe]

The size of the pool.

=item B<vg> I<volumegroup>

The name volume group to use for the pool. This can also be a
L<ZHive::Device::Disk::LVM::VG> object.

=back

Optional Options:

=over 4

=item B<type> I<lvm>|I<zvm>

The type of pool to create. Note that if I<zvm> is specified, while the
pool itself will be ZVM, the data and meta volumes will be created in
the specified LVM VG. Default is L<lvm>.

=item B<poolname> I<name>

The name of the pool. Default is poolN, where N is the next available
number, starting at 1.

=item B<metasize> I<size>[bskmg]

The metadata size to use for the pool. Default is 1.1 times the size of
the pool in terabytes, but with the units being gigabyte. For example,
if the pool is 2t in size, then the metadata size is 2 * 1.1 = 2.2g

=item B<chunksize> I<size>[bskmg]

The chunksize to use for the pool. This ranges from 64k to 1g and it
must be divisible by 64k. If the thinpool is larger than 15.81t, you
must choose a chunksize larger than 64k. Default is 64k.

=back

=back


=head2 LV Methods

=over 4

=item my @lvs = ZHive->lv_list([I<$opts>,] I<%filters>);

Returns a list of logical volumes. This includes both
L<ZHive::Device::Disk::LVM::LV>* and L<ZHive::Device::Disk::ZVM::Thin>
objects.

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Options:

=over 4

=item B<validate_filters> I<1>|I<0>

Whether or not to validate filters. Defaults to 1.

=back

Filters:

=over 4

=back

=item B<name> I<@names>

Array of names to filter against. Supports groups.

=item B<path> I<@paths>

List of paths to filter against.

=item B<pool> I<@pools>

List of pools to filter against.

=item B<orphans> I<0>|I<1>

Returns snapshots that are not in any VM snapshots. Defaults to I<0>

=item B<snap_date> I<date>

Date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_min> I<date>

Date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_max> I<date>

Date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_tag> I<tag>

Returns only snapshots with the provided tag

=item B<snap_name> I<name>

Returns only snapshots of volumes of the name I<name>. Note that I<name>
does not include the date or tag.

=back


=head2 Libvirt Methods

=over 4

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

Options:

=over 4

=item B<size> I<size>[m|UNIT]

Size of the DRBD(s) to be added. This option is required.

=item B<remote> I<host>

The remote I<host> to be used for the DRBD(s) to be added. Required unless
local_only is specified.

=item B<local_only> I<1>|I<0>

Only added the DRBD(s) locally. Default is 0.

=item B<encrypt> I<1>|I<0>

Encrypt each DRBD volume. Note that this will return an array of
L<ZHive::Device::Disk::DM::LUKS>.

=back


=item $z->drbd_import(I<\%opts>, I<@drbd_names>);

Import DRBD(s) from the specified remote host, updating host information
on remote host as well.

Options:

=over 4

=item B<remote_host> I<host>

The remote host from which to import the DRBD(s).

=item B<connect> I<1>|I<0>

Connect the DRBD(s) after they are imported. Default is 0. See
L<drbd-reconnect(8)> if you wish to throttle the connections.

=item B<no-peer-connect> I<1>|I<0>

Do not connect DRBD(s) on the peer after import. Default is 0.

=back


=item my @drbds = $z->drbd_clone(I<\%opts>, I<@drbd_names>);

Clones the first DRBD in I<@drbd_names> as each subsequently passed
DRBD.

Options:

=over 4

=item B<disconnect> I<1>|I<0>

Disconnect the DRBD prior to cloning it. Default is 1.

=item B<snap_local> I<1>|I<0>

Only clone locally. Default is 0.

=item B<date> I<date>

Set the date of the clone(s) to I<date>, which is a L<ZHive::Date> object.

=item B<tag> I<tag>

Set the tag of the clone(s) to I<tag>.

=back


=item $z->drbd_revert(I<\%opts>, I<@drbd_names>);

Revert the DRBD(s) to the snapshots of the specified date and tag, if
they exist. You can also specify the snapshots themselves, instead of
the tag, date, and name.

Options:

=over 4

=item B<local_only> I<1>|I<0>

Only revert the DRBD(s) locally. Default is 0.

=item B<date> I<date>

Date of the snapshot(s) to revert from, which is a L<ZHive::Date> object.

=item B<tag> I<tag>

Tag of the snapshot(s) to revert from.

=back


=item $z->drbd_delete(I<\%opts>, I<@drbd_names>)

Delete the specified DRBD(s). The lower level devices for deleted DRBDs
are renamed to I<date>_deleted_<name>. Allowed options are:

=over 4

=item B<local> I<1>|I<0>

Only delete the DRBD(s) locally. Default is 0.

=back


=item my @vms = $z->drbd_get_vms(I<$drbd>);

Returns an array of L<ZHive::VM> objects that are attached to the given
I<$drbd>, which is a L<ZHive::Device::Disk::DRBD> object. Returns an empty
array if no VMs are found.

=back


=head2 GPG Methods

=over 4

=item ZHive::set_gpg_env();

Set the GPG_AGENT_INFO environment variable if the GPG agent is unlocked,
otherwise throws. Ignored if gnupg version is 2.1 or greater.

=item my $bool = ZHive::gpg_is_unlocked();

Returns 1 if the GPG agent is running and the password is cached,
otherwise returns 0. Also returns 1 if no GPG key is configured (keyless mode).

=item ZHive::gpg_lock();

Stops the GPG agent if it is running.

=item ZHive::gpg_unlock();

Starts the GPG agent if it is not running. This will prompt for the
password if set.

=back


=head2 Corosync Methods

=over 4

=item $z->update_corosync_all(I<$hashref>);

Updates corosync with I<$hashref>, which you can get from
L<ZHive::Corosync>->get_config_hash(). This function also makes sure
all hypervisors have up-to-date SSH and API keys.


=item $z->update_corosync(I<$hashref>);

Updates the local corosync configuration and SSH authorized keys files with
I<$hashref>. Writes corosync configuration, updates root and zhive user SSH
authorized_keys with API and ZHive public keys from all hypervisors, and
reloads zhive-apid if it is running. Does not reload corosync itself - see
update_corosync_all() for that.

=back


=head2 VM Methods

=over 4

=item $z->vm_start([I<\%opts>, ]I<@vm_names>);

Start each VM in I<@vm_names>.

Options:

=over 4

=item B<nowait> I<1>|I<0>

If specified, do not wait for each VM to start prior to returning. Default
is 0.

=back


=item $z->vm_stop([I<\%opts>, ]I<$vm_names>);

Stop each VM in I<@vm_names>.

Options:

=over 4

=item B<reboot> I<1>|I<0>

Instead of stopping I<$vm_name>, reboot it. Default is 0.

=item B<reset> I<1>|I<0>

Instead of stopping I<$vm_name>, reset it. Default is 0.

=item B<power_cycle> I<1>|I<0>

Instead of stopping I<$vm_name>, power cycle it. This is effectively a
shutdown and start up. If used with C<destroy>, then I<$vm_name> will
be destroyed and then started up. Default is 0.

=item B<destroy> I<1>|I<0>

If specified, destroy the VM instead of issuing a graceful
shutdown. Default is 0.

=item B<nowait> I<1>|I<0>

If specified, do not wait for each VM to start prior to returning. Default
is 0.

=back


=item $z->vm_migrate([I<\%opts>, ]I<@vm_names>);

Migrate each VM in I<@vm_names> to the specified host. If no host is
specified, migrates each VM to its other host.

Options:

=over 4

=item B<host> I<hostname>

Assign each I<@vm_name> to I<hostname>.

=item B<nowait> I<1>|I<0>

If specified, do not wait for each VM to migrate prior to
returning. Default is 0.

=back


=item $z->vm_assign([I<\%opts>, ]I<@vm_names>);

Assign each VM in I<@vm_names> to the specified I<hostname> for
I<$reason>. I<hostname> is mutually exclusive with I<clear> and
I<clear-all> and one of these options is required.

Options:

=over 4

=item B<host> I<hostname>

Assign each VM to I<hostname> for I<$reason>.

=item B<clear> I<1>|I<0>

Clear the assignment of I<$reason> for each VM. Default is 0.

=item B<clear-all> I<1>|I<0>

Clear all assignments for each VM. Default is 0.

=item B<reason> I<reason>

Specify the reason for the assignment. Default is C<migrate>.

=item B<score> [-]I<int>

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

Options:

=over 4

=item B<date> I<date>

Specify the date for the snapshots, which is a L<ZHive::Date> object.

=item B<tag> I<tag>

Specify the tag for the snapshots. Default is C<manual>.

=back


=item $z->vm_snapshot_delete(I<@vm_snapshot_names>);

Delete The VM snapshot defined by I<@vm_snapshot_names>.


=item $z->vm_revert(I<\%opts>, I<@vm_names>);

Revert each VM in I<@vm_names> from a snapshot of the given I<tag>
and I<date>.

Options:

=over 4

=item B<destroy> I<1>|I<0>

Destroy the VM prior to reverting. If not specified and the VM is running,
this method will throw. Default is 0.

=item B<date> I<date>

Specify the date of the snapshot to revert from. I<date> is a
L<ZHive::Date> object.

=item B<tag> I<tag>

Specify the tag for the snapshot to revert from.

=item B<backup_date> I<backup_date>

Specify the date to use for the backup snapshot prior to
reverting. I<$backup_date> is a L<ZHive::Date> object. Default is the
current date and time.

=item B<backup_tag> I<backup_tag>

Specify the tag to use for the backup snapshot prior to
reverting. Default is C<reverted>.

=back


=item my $vm = $z->vm_add_from_snapshot(I<$snapshot>[, I<$new_name>[, I<@devices>]]);

Add a VM from a snapshot. If I<$new_name> is not specified, it will use
the name of the VM from the snapshot. This is useful if you are adding
a VM from a snapshot of a VM that was deleted.

I<@devices> is an array of L<ZHive::Device>::* objects. Each device
will be attached to the new VM after it is created.

I<$snapshot> is the exact name of a VM snapshot in the format C<YYYY-mm-dd_HH-MM-SS_tag_vm-name>.


=item my $vm = $z->vm_add(I<%opts>);

Add a new VM from a template using the provided parameters. For additional
information on templates, see L<ZHive::Templates>.

Options:

=over 4

=item B<type> I<type>

The type of VM to add. Currently the only supported type is C<kvm>
(C<kvm/default>), but you can create templates for your own.

=item B<template> I<\%opts>

Options for the chosen template.

=item B<drbd_disks> I<@array>

An array of hashrefs that define a DRBD disk. The hash keys depend on
which template you use, but the default is disk/default.

=item B<devices> I<@array>

An array of hashrefs that define additional devices. The hash keys depend
on which devices and which templates you use.

=back


=item $z->vm_import(I<@xml_files>);

Import virtual machines from the provided XML files.


=item $z->vm_delete(I<@vm_names>);

Delete each VM in I<@vm_names>. When a VM is deleted, its
disks and XML are snapshotted using a date of the current date
and a tag of C<deleted>. If a VM in I<@vm_names> is running,
it will be skipped. To recover a deleted VM, you can run
$z->vm_add_from_snapshot(I<date>_deleted_I<name>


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

Options:

=over 4

=item B<insert> I<path>

Insert the device specified by B<insert> into I<$vm_name>. If
I<@match_list> is not specified, insert into the first available device.

=item B<eject> I<1>|I<0>

Eject media from I<$vm_name>. If only one device has media in it,
I<@match_list> is not required. Default is 0.

=back


=item $z->vm_device_update(I<$opts>, I<$vm_name>, I<@match_filter>);

Update the device (selected by I<@match_filter>) attached to I<$vm_name>
using the information provided by I<$opts>.

I<@match_filter> is a list of dot.path=value strings in the same format
produced by C<get_dot_hash()>. Each element must match at least one
attribute of the target device. Throws if more than one device matches.

Options:

=over 4

=item B<type> I<type>

Type of device (e.g. disk or interface) being updated. Required when the
VM has more than one type of device attached; combined with I<@match_filter>
to select exactly one device.

=item B<update> I<\@update_strings>

An arrayref of dot.path=val strings used to update a device.

=item B<delete> I<\@delete_strings>

An array of dot.path strings used to delete attributes of a device.

=item B<get_xml_only> I<1>|I<0>

After making the changes to the device's twig, return what would be
updated rather than issuing the update. Default is 0.

=item B<config_only> I<1>|I<0>

Update the startup config of I<$vm_name> rather than both its running
and startup config. Default is 0.

=back


=item $z->vm_config(I<$opts>, I<$vm_name>);

Updated I<$vm_name>'s configuration.

Options:

=over 4

=item B<boot_order> I<boot_order>

Update the boot order to I<boot_order>. I<boot_order> is a comma separated
list of bootable devices. Any unique identifier in the dot.path=val format
can be used. The keywords 'cdrom', 'net', and 'disk' may also be used.

=item B<vcpus_max> I<int>

Updated the number of max VCPUS to I<int>.

=item B<vcpus> I<int>

Updated the number of VCPUS to I<int>.

=item B<memory_max> I<int>

Updated the maximum amount of memory to I<int> MiB.

=item B<memory> I<int>

Updated the amount of memory to I<int> MiB.

=item B<config_only> I<1>|I<0>

Update the startup config of I<$vm_name> rather than both its running
and startup config. Default is 0.

=back


=item $z->vm_manage(I<@vm_names>);

For each unmanaged VM in I<@vm_names>, set it to be managed by ZHive.


=item $z->vm_unmanage(I<@vm_names>);

For each managed VM in I<@vm_names>, set it to not be managed by
ZHive.


=item $z->vm_cleanup(I<@vm_names>);

For each VM in I<@vm_names>, clean up any failed states it may have.

=back

=head2 VM and LV Method

=over 4

=item my @orphans = ZHive::get_orphans(I<$opts>, I<$lvs>, I<$vm_snapshots>);

Returns a list of orphans given an arrayref of I<$lvs> and an arrayref
of I<$vm_snapshots>. The type of ophan depends on I<$opts>.

Options:

=over 4

=item B<lv_snapshot_orphans> I<1>|I<0>

Return LV orphans.

=item B<vm_snapshot_orphans> I<1>|I<0>

Return VM snapshot orphans.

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
