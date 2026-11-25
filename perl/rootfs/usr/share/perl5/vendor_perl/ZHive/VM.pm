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

package ZHive::VM;
use parent 'ZHive::Object::XML';

use strict;
use warnings;

no warnings 'redefine';

use ZHive;
use ZHive::Config;
use ZHive::Common;
use ZHive::HV;
use ZHive::Exception;
use ZHive::API::Request;
use ZHive::Template;
use ZHive::Date;
use ZHive::Device;
use ZHive::Device::Disk;
use ZHive::VM::Snapshot;
use ZHive::Pacemaker;
use ZHive::Pacemaker::CIB;

use Sys::Virt;
use Sys::Hostname;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_api_methods
{
	return [
		qw(
			assign
			enable
			disable
			cleanup
			get_name
		)
	];
}

sub _class_vars_serializable
{
	return {
		name => 'vm_name_t',
	};
}

sub _api_local
{
	return { get_name => 1 };
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() }
	};
}

sub _class_vars_required
{
	return [ qw/name/ ];
}


################################################################################
### Sys::Virt constants maps ###################################################
################################################################################

our %_sysvirt_vm_state = (
	&Sys::Virt::Domain::STATE_NOSTATE => 'STATE_NOSTATE',
	&Sys::Virt::Domain::STATE_RUNNING => 'STATE_RUNNING',
	&Sys::Virt::Domain::STATE_BLOCKED => 'STATE_BLOCKED',
	&Sys::Virt::Domain::STATE_PAUSED => 'STATE_PAUSED',
	&Sys::Virt::Domain::STATE_SHUTDOWN => 'STATE_SHUTDOWN',
	&Sys::Virt::Domain::STATE_SHUTOFF => 'STATE_SHUTOFF',
	&Sys::Virt::Domain::STATE_CRASHED => 'STATE_CRASHED',
	&Sys::Virt::Domain::STATE_PMSUSPENDED => 'STATE_PMSUSPENDED',
);

our %_sysvirt_vm_state_reason = (
	&Sys::Virt::Domain::STATE_CRASHED => {
		&Sys::Virt::Domain::STATE_CRASHED_UNKNOWN => 'STATE_CRASHED_UNKNOWN',
		&Sys::Virt::Domain::STATE_CRASHED_PANICKED => 'STATE_CRASHED_PANICKED'
	},
	&Sys::Virt::Domain::STATE_NOSTATE => {
		&Sys::Virt::Domain::STATE_NOSTATE_UNKNOWN => 'STATE_NOSTATE_UNKNOWN'
	},
	&Sys::Virt::Domain::STATE_RUNNING => {
		&Sys::Virt::Domain::STATE_RUNNING_BOOTED => 'STATE_RUNNING_BOOTED',
		&Sys::Virt::Domain::STATE_RUNNING_FROM_SNAPSHOT => 'STATE_RUNNING_FROM_SNAPSHOT',
		&Sys::Virt::Domain::STATE_RUNNING_MIGRATED => 'STATE_RUNNING_MIGRATED',
		&Sys::Virt::Domain::STATE_RUNNING_MIGRATION_CANCELED => 'STATE_RUNNING_MIGRATION_CANCELED',
		&Sys::Virt::Domain::STATE_RUNNING_RESTORED => 'STATE_RUNNING_RESTORED',
		&Sys::Virt::Domain::STATE_RUNNING_SAVE_CANCELED => 'STATE_RUNNING_SAVE_CANCELED',
		&Sys::Virt::Domain::STATE_RUNNING_UNKNOWN => 'STATE_RUNNING_UNKNOWN',
		&Sys::Virt::Domain::STATE_RUNNING_UNPAUSED => 'STATE_RUNNING_UNPAUSED',
		&Sys::Virt::Domain::STATE_RUNNING_WAKEUP => 'STATE_RUNNING_WAKEUP',
		&Sys::Virt::Domain::STATE_RUNNING_CRASHED => 'STATE_RUNNING_CRASHED',
		&Sys::Virt::Domain::STATE_RUNNING_POSTCOPY => 'STATE_RUNNING_POSTCOPY'
	},
	&Sys::Virt::Domain::STATE_BLOCKED => {
		&Sys::Virt::Domain::STATE_BLOCKED_UNKNOWN => 'STATE_BLOCKED_UNKNOWN'
	},
	&Sys::Virt::Domain::STATE_PAUSED => {
		&Sys::Virt::Domain::STATE_PAUSED_DUMP => 'STATE_PAUSED_DUMP',
		&Sys::Virt::Domain::STATE_PAUSED_FROM_SNAPSHOT => 'STATE_PAUSED_FROM_SNAPSHOT',
		&Sys::Virt::Domain::STATE_PAUSED_IOERROR => 'STATE_PAUSED_IOERROR',
		&Sys::Virt::Domain::STATE_PAUSED_MIGRATION => 'STATE_PAUSED_MIGRATION',
		&Sys::Virt::Domain::STATE_PAUSED_SAVE => 'STATE_PAUSED_SAVE',
		&Sys::Virt::Domain::STATE_PAUSED_UNKNOWN => 'STATE_PAUSED_UNKNOWN',
		&Sys::Virt::Domain::STATE_PAUSED_USER => 'STATE_PAUSED_USER',
		&Sys::Virt::Domain::STATE_PAUSED_WATCHDOG => 'STATE_PAUSED_WATCHDOG',
		&Sys::Virt::Domain::STATE_PAUSED_SHUTTING_DOWN => 'STATE_PAUSED_SHUTTING_DOWN',
		&Sys::Virt::Domain::STATE_PAUSED_SNAPSHOT => 'STATE_PAUSED_SNAPSHOT',
		&Sys::Virt::Domain::STATE_PAUSED_CRASHED => 'STATE_PAUSED_CRASHED',
		&Sys::Virt::Domain::STATE_PAUSED_STARTING_UP => 'STATE_PAUSED_STARTING_UP',
		&Sys::Virt::Domain::STATE_PAUSED_POSTCOPY => 'STATE_PAUSED_POSTCOPY',
		&Sys::Virt::Domain::STATE_PAUSED_POSTCOPY_FAILED => 'STATE_PAUSED_POSTCOPY_FAILED'
	},
	&Sys::Virt::Domain::STATE_SHUTDOWN => {
		&Sys::Virt::Domain::STATE_SHUTDOWN_UNKNOWN => 'STATE_SHUTDOWN_UNKNOWN',
		&Sys::Virt::Domain::STATE_SHUTDOWN_USER => 'STATE_SHUTDOWN_USER'
	},
	&Sys::Virt::Domain::STATE_SHUTOFF => {
		&Sys::Virt::Domain::STATE_SHUTOFF_CRASHED => 'STATE_SHUTOFF_CRASHED',
		&Sys::Virt::Domain::STATE_SHUTOFF_DESTROYED => 'STATE_SHUTOFF_DESTROYED',
		&Sys::Virt::Domain::STATE_SHUTOFF_FAILED => 'STATE_SHUTOFF_FAILED',
		&Sys::Virt::Domain::STATE_SHUTOFF_FROM_SNAPSHOT => 'STATE_SHUTOFF_FROM_SNAPSHOT',
		&Sys::Virt::Domain::STATE_SHUTOFF_MIGRATED => 'STATE_SHUTOFF_MIGRATED',
		&Sys::Virt::Domain::STATE_SHUTOFF_SAVED => 'STATE_SHUTOFF_SAVED',
		&Sys::Virt::Domain::STATE_SHUTOFF_SHUTDOWN => 'STATE_SHUTOFF_SHUTDOWN',
		&Sys::Virt::Domain::STATE_SHUTOFF_UNKNOWN => 'STATE_SHUTOFF_UNKNOWN'
	},
	&Sys::Virt::Domain::STATE_PMSUSPENDED => {
		&Sys::Virt::Domain::STATE_PMSUSPENDED_UNKNOWN => 'STATE_PMSUSPENDED_UNKNOWN',
		&Sys::Virt::Domain::STATE_PMSUSPENDED_DISK_UNKNOWN => 'STATE_PMSUSPENDED_DISK_UNKNOWN'
	}
);

our %_sysvirt_vm_state_text = (
	STATE_NOSTATE => 'The VM is active, but is not running / blocked (eg idle)',
	STATE_RUNNING => 'The VM is active and running',
	STATE_BLOCKED => 'The VM is active, but execution is blocked',
	STATE_PAUSED => 'The VM is active, but execution has been paused',
	STATE_SHUTDOWN => 'The VM is active, but in the shutdown phase',
	STATE_SHUTOFF => 'The VM is inactive, and shut down.',
	STATE_CRASHED => 'The VM is inactive, and crashed.',
	STATE_PMSUSPENDED => 'The VM is active, but in power management suspend state'
);

our %_sysvirt_vm_state_reason_text = (
	STATE_CRASHED_UNKNOWN => 'It is not known why the VM has crashed',
	STATE_CRASHED_PANICKED => 'The VM has crashed due to a kernel panic',
	STATE_NOSTATE_UNKNOWN => 'It is not known why the VM has no state',
	STATE_PAUSED_DUMP => 'The VM is paused due to a core dump operation',
	STATE_PAUSED_FROM_SNAPSHOT => 'The VM is paused due to a snapshot',
	STATE_PAUSED_IOERROR => 'The VM is paused due to an I/O error',
	STATE_PAUSED_MIGRATION => 'The VM is paused due to migration',
	STATE_PAUSED_SAVE => 'The VM is paused due to a save operation',
	STATE_PAUSED_UNKNOWN => 'It is not known why the VM has paused',
	STATE_PAUSED_USER => 'The VM is paused at admin request',
	STATE_PAUSED_WATCHDOG => 'The VM is paused due to the watchdog',
	STATE_PAUSED_SHUTTING_DOWN => 'The VM is paused while VM shutdown takes place',
	STATE_PAUSED_SNAPSHOT => 'The VM is paused while a snapshot takes place',
	STATE_PAUSED_CRASHED => 'The VM is paused due to a kernel panic',
	STATE_PAUSED_STARTING_UP => 'The VM is paused as it is being started up.',
	STATE_PAUSED_POSTCOPY => 'The VM is paused as post-copy migration is taking place',
	STATE_PAUSED_POSTCOPY_FAILED => 'The VM is paused as post-copy migration failed',
	STATE_RUNNING_BOOTED => 'The VM is running after being booted',
	STATE_RUNNING_FROM_SNAPSHOT => 'The VM is running after restore from snapshot',
	STATE_RUNNING_MIGRATED => 'The VM is running after migration',
	STATE_RUNNING_MIGRATION_CANCELED => 'The VM is running after migration abort',
	STATE_RUNNING_RESTORED => 'The VM is running after restore from file',
	STATE_RUNNING_SAVE_CANCELED => 'The VM is running after save cancel',
	STATE_RUNNING_UNKNOWN => 'It is not known why the VM has started',
	STATE_RUNNING_UNPAUSED => 'The VM is running after a resume',
	STATE_RUNNING_WAKEUP => 'The VM is running after wakeup from power management suspend',
	STATE_RUNNING_CRASHED => 'The VM was restarted after crashing',
	STATE_RUNNING_POSTCOPY => 'The VM is running but post-copy is taking place',
	STATE_BLOCKED_UNKNOWN => 'The VM is blocked for an unknown reason',
	STATE_SHUTDOWN_UNKNOWN => 'It is not known why the VM has shutdown',
	STATE_SHUTDOWN_USER => 'The VM is shutdown due to admin request',
	STATE_SHUTOFF_CRASHED => 'The VM is shutoff after a crash',
	STATE_SHUTOFF_DESTROYED => 'The VM is shutoff after being destroyed',
	STATE_SHUTOFF_FAILED => 'The VM is shutoff due to a virtualization failure',
	STATE_SHUTOFF_FROM_SNAPSHOT => 'The VM is shutoff after a snapshot',
	STATE_SHUTOFF_MIGRATED => 'The VM is shutoff after migration',
	STATE_SHUTOFF_SAVED => 'The VM is shutoff after a save',
	STATE_SHUTOFF_SHUTDOWN => 'The VM is shutoff due to controlled shutdown',
	STATE_SHUTOFF_UNKNOWN => 'It is not known why the VM has shutoff',
	STATE_PMSUSPENDED_UNKNOWN => 'It is not known why the VM was suspended to RAM',
	STATE_PMSUSPENDED_DISK_UNKNOWN => 'It is not known why the VM was suspended to disk'
);

################################################################################
### Class Methods ##############################################################
################################################################################

sub add_from_snapshot
{
	my ($class, %opts) = @_;

	if (ZHive::VM->list({ quiet => 1 }, name => [$opts{name}])) {
		throw("$opts{name} already exists.");
	}

	my $snap = $opts{snapshot};
	my $snap_name = $snap->get_name();
	my $snap_date = $snap->snapshot_date();
	my $snap_tag = $snap->snapshot_tag();
	my $meta = $snap->get_metadata();
	my @interfaces = $snap->find_devices('interface');
	my @disks = $snap->get_disks();

	# Prepare snapshot
	$snap->set_name($opts{name});
	$snap->delete_uuid();

	# Delete MAC addresses from interfaces
	$_->delete_mac() foreach @interfaces;

	my $next_suffix = 0;
	my %suffixes;
	foreach my $disk (@disks) {
		my $name = $disk->get_name();
		my $suffix;
		if ($name =~ m!^${snap_name}_(\d+)(-luks)?$!) {
			my $suffix = $1;
			$suffixes{$disk->get_path()} = $suffix;
			if ($suffix > $next_suffix) {
				$next_suffix = $suffix;
			}
		}
	}

	$next_suffix++;

	foreach my $disk (@disks) {
		my $name = $disk->get_name();
		my $path = $disk->get_path();
		my $disk_class = $meta->{$path}->{class};

		
		my $new_name = "$opts{name}_";
		if (defined($suffixes{$path})) {
			$new_name .= $suffixes{$path};
		}
		else {
			$new_name .= $next_suffix;
			$next_suffix++;
		}

		my $new_disk = $disk_class->add_from_snapshot(
			{
				snap_date => $snap_date,
				snap_tag => $snap_tag,
				snap_name => $name,
				config => $meta->{$path}->{config}
			},
			$new_name);

		# Ordinarily you might want to use get_twig->copy so that the destination
		# is not modifying the same object. In this case, we don't care because
		# that object will go out of scope when this function returns. In addition,
		# we wish to modify the device inside the existing XML twig heirarchy so
		# in fact copy would break that.
		$new_disk->set_twig($disk->get_twig());

		# Since we are using the snapshot origin twig, the path to the disk must
		# be updated with the new path.
		$new_disk->update_disk_path();
	}

	return $class->import_xml($snap->get_twig());
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my $valid_filters = _valid_filters();
	my $base_groupdir = ZHive::Config->paths->groups() . '/vm';

	my $vms = status();

	my $h;
	foreach my $filter (keys(%filters)) {
		if ($filter eq 'name') {
			$h->{id} = {
				input => [ keys(%$vms) ],
				filter => $filters{$filter},
				groupdir => $base_groupdir,
				noun => 'VM',
				case_sensitive => 1,
				%$opts
			};
			next;
		}
		if ($filter eq 'failure_reason') {
			$h->{failure_reason} = {
				input => [ keys(%{ { map { ($vms->{$_}->{failure_reason} ? $vms->{$_}->{failure_reason} : '') => 1 } keys(%$vms) } }) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'VM',
				validate_filters => 0,
				%$opts
			};
			next;
		}
		if ($filter eq 'location') {
			$h->{node} = {
				input => [ keys(%{ { map { ($vms->{$_}->{node} ? $vms->{$_}->{node} : '') => 1 } keys(%$vms) } }) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'VM',
				validate_filters => 0,
				%$opts
			};
			next;
		}
		if ($filter eq 'assignment') {
			$h->{assigned_node} = {
				input => [ keys(%{ { map { ($vms->{$_}->{assigned_node} ? $vms->{$_}->{assigned_node} : '') => 1 } keys(%$vms) } }) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'VM',
				validate_filters => 0,
				%$opts
			};
			next;
		}

		if (! $valid_filters->{$filter} ) {
			throw("Invalid filter $filter");
		}

		$h->{$filter} = {
			input => [ keys(%{ $valid_filters->{$filter} }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'VM',
			%$opts
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$vms)))) {
		push(@ret, ZHive::VM->new(name => $hash->{id}));
	}

	if (wantarray) {
		return sort { $a->{name} cmp $b->{name} } @ret;
	}
	elsif (@ret > 1) {
		throw("More than one match found but caller expected single result.");
	}
	else {
		return $ret[0];
	}
}

sub assign
{
	my ($self, %args) = @_;

	if (! $args{host} && ! $args{clear} && ! $args{'clear-all'}) {
		$self->throw("Must specify argument 'host', 'clear' or 'clear-all'");
	}

	my $cib = $args{cib};
	$cib //= ZHive::Pacemaker::CIB->new();

	$args{score} //= 100;
	$args{reason} //= 'migrate';

	if ($args{reason} !~ /^[a-zA-Z0-9-]+$/) {
		$self->throw("Reason is invalid, may only contain [a-zA-Z0-9-]: $args{reason}");
	}

	my $assignments = $self->get_assignments();

	# Read in the current assignments and merge them into the json assignments,
	# overriding any json in favor of active assignments.
	my $res_constraints = $cib->location_info();
	if (defined($res_constraints->{$self->get_name()})) {
		$res_constraints = $res_constraints->{$self->get_name()};
	}
	foreach my $h (keys %$res_constraints) {
		next unless defined $res_constraints->{$h}->{id};
		my ($reason) = $res_constraints->{$h}->{id} =~ m!^([^_]+)_!;
		# Only assign the reason if it was valid.
		if ($reason) {
			$assignments->{$h}->{$reason} = $res_constraints->{$h}->{score};
		}
	}

	# Clear the old reason assignment since we will add it below (or not if it is being cleared).
	$assignments = _assignment_clear_reason($assignments, $args{reason});

	if ($args{host}) {
		# add <reason> entry to "assignments" for the specified host
		$assignments->{$args{host}}->{$args{reason}} = $args{score};
	}
	elsif ($args{'clear-all'}) {
		foreach my $h (keys %$assignments) {
			$assignments->{$h} = {};
		}
	}

	$self->_assignment_update($assignments, $cib);

	# If cib was not passed, then commit. If cib was passed, it is the caller's responsibility to commit.
	if (!$args{cib}) {
		$cib->commit();
	}

	return 1;
}

sub get_assignments
{
	require JSON;

	my ($self, %args) = @_;

	my $assignments;

	if ($args{cib}) {
		$assignments = $args{cib}->resource_attr(type => 'meta', key => 'assignments', resource => $self->get_name());
	}
	else {
		$assignments = ZHive::Pacemaker->resource_attr(type => 'meta', key => 'assignments', resource => $self->get_name());
	}

	return {} unless defined($assignments);

	if ($args{host}) {
		return JSON::from_json($assignments->{$args{host}});
	}

	return JSON::from_json($assignments);
}

sub enable
{
	my ($self, %args) = @_;

	return _pcs_resource($args{cib}, 'enable', $self->get_name());
}

sub disable
{
	my ($self, %args) = @_;

	my $cib = $args{cib};
	$cib //= ZHive::Pacemaker::CIB->new();

	if ($args{destroy}) {
		$cib->pcs(qw/resource meta/, $self->get_name(), 'force_stop_once=true');
	}
	if ($args{power_cycle}) {
		$cib->pcs(qw/resource meta/, $self->get_name(), 'power_cycle_once=true');
	}

	$cib->pcs(qw/resource disable/, $self->get_name());

	if (!$args{cib}) {
		$cib->commit();
	}

	return 1;
}

sub destroy
{
	my ($self, %args) = @_;

	$args{destroy} = 1;

	return $self->disable(%args);
}

sub reboot
{
	my $self = shift;

	my $location = $self->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $r_vm = $req->add($self);
		my $result = $r_vm->reboot();
		async_send_requests($req);
		return $req->result($result);
	}

	return $self->libvirt_reboot();
}

sub reset
{
	my $self = shift;

	my $location = $self->locate();
	if ($location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $r_vm = $req->add($self);
		my $result = $r_vm->reset();
		async_send_requests($req);
		return $req->result($result);
	}

	return $self->libvirt_reset();
}

sub manage
{
	my ($self, %args) = @_;

	return _pcs_resource($args{cib}, 'manage', $self->get_name());
}

sub unmanage
{
	my ($self, %args) = @_;

	return _pcs_resource($args{cib}, 'unmanage', $self->get_name());
}

sub cleanup
{
	my ($self, %args) = @_;

	if ($args{enable} && $args{disable}) {
		$self->throw("'enable' and 'disable' are mutually exclusive options.");
	}

	if ($args{enable}) {
		_pcs_resource($args{cib}, 'enable', $self->get_name());
	}

	if ($args{disable}) {
		_pcs_resource($args{cib}, 'disable', $self->get_name());
	}

	return _pcs_resource($args{cib}, 'refresh', $self->get_name());
}

sub locate
{
	my $self = shift;

	$self->{location} = ZHive::Pacemaker->locate($self->get_name());

	return $self->{location};
}

sub is_defined
{
	my $self = shift;

	my $ret = 1;

	# This makes the assumption that if _sysvirt_dom() fails to return
	# a domain object that it was not defined. Perhaps this could be
	# handled better.
	try {
		$self->_sysvirt_dom();
	};
	catch {
		$ret = 0;
	};

	return $ret;
}

sub is_active
{
	my $self = shift;

	my $location = $self->locate();
	if (defined($location) && $location ne hostname()) {
		my $req = ZHive::API::Request->new(host => $location);
		my $r_vm = $req->add($self);
		my $result = $r_vm->is_active();
		async_send_requests($req);
		return $req->result($result);
	}

	return ($self->state() =~ /RUNNING|BLOCKED|PAUSED|SUSPENDED/);
}

sub state
{
	my ($self, $text) = @_;

	my $dom = $self->_sysvirt_dom();
	my ($state, $reason);
	try {
		($state, $reason) = $dom->get_state();
	};
	catch {
		$self->throw("Failed to get state for $self->{name}.");
	};

	return $_sysvirt_vm_state_text{$_sysvirt_vm_state{$state}} if $text;
	return $_sysvirt_vm_state{$state};
}

sub state_reason
{
	my ($self, $text) = @_;

	my $dom = $self->_sysvirt_dom();
	my ($state, $reason);
	try {
		($state, $reason) = $dom->get_state();
	};
	catch {
		$self->throw("Failed to get state reason for $self->{name}.");
	};

	return $_sysvirt_vm_state_reason_text{$_sysvirt_vm_state_reason{$state}->{$reason}} if $text;
	return $_sysvirt_vm_state_reason{$state}->{$reason};
}

sub libvirt_create
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->create();
	};
	catch {
		$self->throw("Failed to start $self->{name}.");
	};

	return 1;
}

sub libvirt_shutdown
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->shutdown();
	};
	catch {
		$self->throw("Failed to shutdown $self->{name}.");
	};

	return 1;
}

sub libvirt_destroy
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->destroy();
	};
	catch {
		$self->throw("Failed to destroy $self->{name}.");
	};

	return 1;
}

sub libvirt_suspend
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->suspend();
	};
	catch {
		$self->throw("Failed to suspend $self->{name}.");
	};

	return 1;
}

sub libvirt_resume
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->resume();
	};
	catch {
		$self->throw("Failed to resume $self->{name}.");
	};

	return 1;
}

sub libvirt_reboot
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->reboot();
	};
	catch {
		$self->throw("Failed to reboot $self->{name}.");
	};

	return 1;
}

sub libvirt_reset
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->reset();
	};
	catch {
		$self->throw("Failed to reboot $self->{name}.");
	};

	return 1;
}

sub libvirt_migrate
{
	my ($self, $dest, $migration_options) = @_;

	$migration_options //= 0;

	if (! defined($dest)) {
		$self->throw("Missing required argument destination.");
	}

	if (! ZHive::HV->list(name => [$dest])) {
		$self->throw("The host $dest is not managed by ZHive.");
	}

	$migration_options |= Sys::Virt::Domain::MIGRATE_PEER2PEER;

	my $transport = ZHive::Config->libvirt->migration->transport();
	if ($transport eq 'ssh-tunnelled') {
		$migration_options |= Sys::Virt::Domain::MIGRATE_TUNNELLED;
	}
	elsif ($transport ne 'tcp-connect') {
		$self->throw("Check /etc/zhive/zhive.conf: Unknown option for libvirt->migration->transport: '$transport'");
	}

	if (ZHive::Config->libvirt->migration->live()) {
		$migration_options |= Sys::Virt::Domain::MIGRATE_LIVE;
	}

	my $dom = $self->_sysvirt_dom();
	try {
		$dom->migrate_to_uri("qemu+ssh://$dest/system?command=/usr/libexec/zhive-api.virsh",
			{}, $migration_options);
	};
	catch {
		$self->throw("Failed to migrate $self->{name}.", $@);
	};

	return 1;
}

sub libvirt_undefine
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();
	try {
		$dom->undefine();
	};
	catch {
		$self->throw("Unable to undefine $self->{name}.");
	};

	return 1;
}

sub libvirt_define
{
	my ($self, $xml) = @_;

	my $virt = ZHive::libvirt();
	try {
		$self->{_dom} = $virt->define_domain($xml);
	};
	catch {
		$self->throw("Unable to define $self->{name}.");
	};

	return 1;
}

sub libvirt_update_device
{
	my ($self, $device) = @_;

	my $opts = {};
	if (ref($device) eq 'HASH') {
		($self, $opts, $device) = @_;
	}

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->update_device($device->get_xml(), Sys::Virt::Domain::DEVICE_MODIFY_CONFIG);
	};
	catch {
		$self->throw("Failed to modify device for $self->{name}.");
	};

	if (!$opts->{config_only} && $self->is_active()) {
		try {
			# Delete any attributes that cannot be updated live.
			# We make a copy so as not to update the existing device:
			my $twig = $device->get_twig()->copy();
			my $boot = $twig->first_child('boot');
			$boot->delete() if $boot;
			$dom->update_device($twig->sprint(), Sys::Virt::Domain::DEVICE_MODIFY_FORCE);
		};
		catch {
			$self->throw("Failed to modify device for $self->{name}.");
		};
	}

	return 1;
}

sub libvirt_get_uuid
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();
	my $uuid;
	try {
		$uuid = $dom->get_uuid_string();
	};
	catch {
		$self->throw("Unable to obtain UUID for $self->{name}.");
	};

	return $uuid;
}

sub libvirt_set_vcpus
{
	my ($self, $count) = @_;

	my $opts = {};
	if (ref($count) eq 'HASH') {
		($self, $opts, $count) = @_;
	}

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->set_vcpus($count, Sys::Virt::Domain::DEVICE_MODIFY_CONFIG);
	};
	catch {
		$self->throw("Failed to update vcpu count for $self->{name}.");
	};

	if (!$opts->{config_only} && $self->is_active()) {
		try {
			$dom->set_vcpus($count);
		};
		catch {
			$self->throw("Failed to update vcpu count for $self->{name}.");
		};
	}

	return 1;
}

sub libvirt_set_memory
{
	my ($self, $mem) = @_;

	my $opts = {};
	if (ref($mem) eq 'HASH') {
		($self, $opts, $mem) = @_;
	}

	# Accept human-readable sizes (e.g. '12g'); convert to numeric MiB first.
	$mem = convert_to_unit($mem, 'm') if $mem =~ /[a-zA-Z]/;

	# libvirt set_memory() takes KiB
	$mem = $mem * 1024;

	my $dom = $self->_sysvirt_dom();

	try {
		$dom->set_memory($mem, Sys::Virt::Domain::DEVICE_MODIFY_CONFIG);
	};
	catch {
		$self->throw("Failed to update memory for $self->{name}.");
	};

	if (!$opts->{config_only} && $self->is_active()) {
		try {
			$dom->set_memory($mem);
		};
		catch {
			$self->throw("Failed to update memory for $self->{name}.");
		};
	}

	return 1;
}

sub get_memory
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $mem_twig = $twig->first_child('currentMemory');

	my $ret;
	my $unit = $mem_twig->att('unit');
	my $mem = $mem_twig->text();
	if ($unit eq 'KiB') {
		$ret = $mem / 1024;
	}
	elsif ($unit eq 'MiB') {
		$ret = $mem;
	}
	else {
		$self->throw("Unexpected unit for currentMemory: $unit");
	}

	return $ret;
}

sub set_memory
{
	my ($self, $mem) = @_;

	# Accept human-readable sizes (e.g. '12g'); convert to numeric MiB.
	$mem = convert_to_unit($mem, 'm') if $mem =~ /[a-zA-Z]/;

	my $twig = $self->get_twig();
	my $mem_twig = $twig->first_child('currentMemory');
	$mem_twig->set_att('unit', 'MiB');
	$mem_twig->set_text($mem);

	return 1;
}

sub get_max_memory
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $mem_twig = $twig->first_child('memory');

	my $ret;
	my $unit = $mem_twig->att('unit');
	my $mem = $mem_twig->text();
	if ($unit eq 'KiB') {
		$ret = $mem / 1024;
	}
	elsif ($unit eq 'MiB') {
		$ret = $mem;
	}
	else {
		$self->throw("Unexpected unit for memory: $unit");
	}

	return $ret;
}

sub set_max_memory
{
	my ($self, $mem) = @_;

	# Accept human-readable sizes (e.g. '16g'); convert to numeric MiB.
	$mem = convert_to_unit($mem, 'm') if $mem =~ /[a-zA-Z]/;

	my $twig = $self->get_twig();
	my $mem_twig = $twig->first_child('memory');
	$mem_twig->set_att('unit', 'MiB');
	$mem_twig->set_text($mem);

	return 1;
}

sub get_vcpus
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $vcpu_twig = $twig->first_child('vcpu');
	my $vcpus = $vcpu_twig->att('current');
	if (! defined($vcpus)) {
		$vcpus = $vcpu_twig->text();
	}

	return $vcpus;
}

sub set_vcpus
{
	my ($self, $count) = @_;

	my $twig = $self->get_twig();
	my $vcpu_twig = $twig->first_child('vcpu');
	$vcpu_twig->set_att('current', $count);

	return 1;
}

sub get_max_vcpus
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $vcpu_twig = $twig->first_child('vcpu');

	return $vcpu_twig->text();
}

sub set_max_vcpus
{
	my ($self, $count) = @_;

	my $twig = $self->get_twig();
	my $vcpu_twig = $twig->first_child('vcpu');
	$vcpu_twig->set_text($count);

	return 1;
}

sub set_boot_order
{
	my ($self, @devices) = @_;

	# If there are no devices set with a boot order, <os><boot dev='*'/></os>
	# is set in the XML. If the above entry(s) exists in the XML, boot orders
	# cannot bet set per device, so we delete it.
	my $twig = $self->get_twig();
	my $os_twig = $twig->first_child('os');
	my @boot_twigs = $os_twig->children('boot');
	foreach my $boot_twig (@boot_twigs) {
		$boot_twig->delete();
	}

	foreach my $device ($self->find_devices()) {
		$device->del_boot_order();
	}

	my $order = 1;
	foreach my $device (@devices) {
		$device->set_boot_order($order);
		$order++;
	}

	return 1;
}

sub commit_xml
{
	my $self = shift;

	my $xml = $self->get_xml();

	return $self->libvirt_define($xml);
}

sub get_boot_type
{
	my $self = shift;

	my $twig = $self->get_twig();
	$twig = $twig->root();

	foreach my $c1 ($twig->children('os')) {
		foreach my $c2 ($c1->children()) {
			if ($c2->tag() eq 'boot') {
				return $c2->att('dev');
			}
		}
	}

	return 'bootorder';
}

sub find_devices
{
	my ($self, $devtype, @match_list) = @_;

	my @device_twigs = $self->_device_twig_list();

	my @devices_matched;
	foreach my $dev_twig (@device_twigs) {
		next if (defined($devtype) && $dev_twig->tag() ne $devtype);

		my $device = ZHive::Device->from_twig($dev_twig);

		if ($device->match_dots(@match_list)) {
			push (@devices_matched, $device);
		}
	}

	return @devices_matched;
}

sub update_device
{
	my ($self, @args) = @_;
	return $self->update_devices(@args);
}

sub update_devices
{
	my ($self, @devices) = @_;

	my $opts = {};
	if (ref($devices[0]) eq 'HASH') {
		$opts = shift(@devices);
	}

	if (! @devices) {
		return 0;
	}

	my $location = $self->locate();
	if (defined($location) && $location ne hostname()) {
		$self->throw("$self->{name} is running but not on this host (running on $location); cannot update devices.");
	}

	foreach my $device (@devices) {
		$self->libvirt_update_device($opts, $device);
	}

	return 1;
}

sub attach_device
{
	my ($self, @devices) = @_;
	return $self->attach_devices(@devices);
}

sub attach_devices
{
	my ($self, @devices) = @_;

	my $location = $self->locate();
	if (defined($location) && $location ne hostname()) {
		$self->throw("$self->{name} is running but not on this host (running on $location); cannot attach device.");
	}

	@devices = map {
		if (!ref($_)) {
			$self->throw("$_ is neither a hash nor a device object.");
		}

		(ref($_) eq 'HASH' && exists($_->{type})) ? ZHive::Device->from_template(%$_) : $_;
	} @devices;

	$self->_attach_devices(@devices);

	$self->_update_config_date();

	return 1;
}

# Can work on a virsh object but does not depend on its existence as a
# Pacemaker resource.
sub _attach_devices
{
	my ($self, @devices) = @_;

	my $dom = $self->_sysvirt_dom();
	my $is_active = $self->is_active();

	foreach my $device (@devices) {
		if (ref($device) =~ m!ZHive::Device::Disk!) {
			my $pid = $device->in_use();
			if ($pid) {
				my $vm_name = $self->get_name();
				my $path = $device->get_path();
				$self->throw("'$path' is in use by process ID '$pid'. Refusing to attach $vm_name.");
			}

			if ($device->holders) {
				my $vm_name = $self->get_name();
				my $path = $device->get_path();
				$self->throw("'$path' is being held open by one or more device. Refusing to attach to $vm_name.");
			}
		}

		$device->pre_attach($self);

		my $xml = $device->get_xml();

		if ($is_active) {
			try {
				$dom->attach_device($xml, Sys::Virt::Domain::DEVICE_MODIFY_LIVE);
			};
			catch {
				my $e = $@;
				$device->post_detach($self);
				$self->throw("Failed to attach device to $self->{name}: " . $e->message());
			};
		}

		try {
			$dom->attach_device($xml, Sys::Virt::Domain::DEVICE_MODIFY_CONFIG);
		};
		catch {
			$device->post_detach($self);
			$self->throw("Failed to attach device to $self->{name}.");
		};

		# Add the device to the end of the XML device list that is memory resident
		# in the twig of $self to remain consistent with XML maintained by libvirt.
		# This prevents us from having to reload the XML from libvirt. If there is
		# no twig, then there is nothing to do because it will grab it form libvirt
		# if it needs it.
		if ($self->has_twig()) {
			$self->add_twig_child('domain.devices', $device->get_twig());
		}
	}

	return 1
}

sub detach_device
{
	my ($self, @devices) = @_;

	return $self->detach_devices(@devices);
}

sub detach_devices
{
	my ($self, @devices) = @_;

	@devices = map {
		if (!ref($_)) {
			$self->throw("$_ is neither a hash nor a device object.");
		}

		(ref($_) eq 'HASH' && exists($_->{type})) ? $self->find_devices($_->{type}, @{ $_->{match_list} }) : $_;
	} @devices;

	my $location = $self->locate();
	if (defined($location) && $location ne hostname()) {
		$self->throw("$self->{name} is not running nor assigned to this host, cannot detach device.");
	}

	my $dom = $self->_sysvirt_dom();
	my $is_active = $self->is_active();
	my $refresh_xml = 0;
	foreach my $device (@devices) {
		my $xml = $device->get_xml();

		if ($is_active) {
			try {
				$dom->detach_device($xml, Sys::Virt::Domain::DEVICE_MODIFY_LIVE);
			};
			catch {
				# The XML state is inconsistent so delete it from the class object.
				$self->delete_xml();
				$self->throw("Failed to detach device from $self->{name}.");
			};
		}

		try {
			$dom->detach_device($xml, Sys::Virt::Domain::DEVICE_MODIFY_CONFIG);
		};
		catch {
			$self->delete_xml();
			$self->throw("Failed to detach device from $self->{name}.");
		};

		$device->post_detach($self);

		# If the device is already a member of the existing virtual machine XML twig,
		# then just delete it. Otherwise, refresh the XML for the VM after detaching
		# the list of devices.
		my $parent = $device->get_twig()->parent();
		if (defined($parent) && $parent eq $self->get_twig_by_path('domain.devices')) {
			$device->get_twig()->delete();
		}
		else {
			$refresh_xml = 1;
		}
	}

	$self->libvirt_get_xml() if $refresh_xml && $self->has_twig();

	return 1;
}

sub import_xml
{
	require XML::Twig;

	my ($class, $xml, @devices) = @_;

	my ($twig, $name);
	if (ref($xml) eq 'XML::Twig' || ref($xml) eq 'XML::Twig::Elt') {
		$twig = $xml;
		$xml = $twig->sprint();
	}
	else {
		$twig = XML::Twig->new();
		$twig->parse($xml);
		$twig = $twig->root();
	}

	$name = $twig->first_child_text('name');

	if (! defined($name)) {
		throw("Required attribute 'name' was not found in Twig", data => [ $twig, $xml ]);
	}

	if ($class->get_vm_by_name($name)) {
		throw("$name already exists.");
	}

	my $localhost = hostname();

	# Note that $vm must exist as an object even though it does not yet exist in the cluster nor libvirt.
	my $vm = ZHive::VM->new(name => $name);
	$vm->libvirt_define($xml);

	my $op_settings = ZHive::Config->ocf->op();
	my $cib = ZHive::Pacemaker::CIB->new();
	$cib->add(qw/resource create/, $name, 'ocf:zhive:vm-drbd',
			qw/op monitor/,
				'interval=' . $op_settings->monitor->interval(),
				'timeout=' . $op_settings->monitor->timeout(),
			qw/op start/,
				'timeout=' . $op_settings->start->timeout(),
			qw/op stop/,
				'timeout=' . $op_settings->stop->timeout(),
			qw/op migrate_to/,
				'timeout=' . $op_settings->migrate_to->timeout(),
				'on-fail=' . $op_settings->migrate_to->on_fail(),
			qw/op migrate_from/,
				'timeout=' . $op_settings->migrate_from->timeout(),
			'meta',
				'allow-migrate=true',
				'start_prio=50',
				'target-role=Stopped',
				"config_last_updated=$localhost," . time()
		);

	if ($vm->is_active()) {
		$vm->enable(cib => $cib);
	}

	$vm->assign(host => $localhost, cib => $cib);

	# Attach any devices that were passed. We do this here so that config_last_updated
	# does not get updated for every device. The XML does not get published until
	# after the $cib->commit() below.
	$vm->_attach_devices(@devices);

	$cib->commit();

	$vm = $class->get_vm_by_name($name);

	if (!defined($vm)) {
		throw("Succesfully imported the resource, but could not obtain VM object. This should never happen.");
	}

	return $vm;
}

sub snapshot
{
	my ($self, %args) = @_;

	my $active = $self->is_active();

	# Cannot pause unless the VM is active.
	my $pause = delete($args{pause}) && $active;

	# Freeze guest I/O before snapshotting active VMs. The agent flushes
	# dirty buffers and optionally acquires a MySQL read lock. If the agent
	# socket is absent or unresponsive the snapshot proceeds without it.
	my $agent;
	if ($active) {
		require ZHive::VM::GuestAgent;
		my $tag = $args{tag} // 'manual';
		my @mysql_tags = ZHive::Config->guest->mysql_freeze_tags();
		my $want_mysql = grep { $_ eq $tag } @mysql_tags;
		$agent = ZHive::VM::GuestAgent->new(vm_name => $self->get_name());
		$agent->freeze(mysql => $want_mysql) or undef($agent);
	}

	$self->libvirt_suspend() if $pause;

	# Wrap from_vm so that resume and thaw always run even on failure.
	my ($snap, $err);
	eval {
		$snap = ZHive::VM::Snapshot->from_vm($self, %args);
	};
	$err = $@;

	$self->libvirt_resume() if $pause;
	$agent->thaw() if $agent;

	die $err if $err;
	return $snap;
}

sub refresh_disks
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	# Only refresh if the VM is in an active state.
	return 1 if !$self->is_active();

	foreach my $disk ($self->get_disks()) {
		$disk->resize();

		my $path = $disk->get_path();
		my $size = $disk->getsize64();

		try {
			$dom->block_resize($path, $size, Sys::Virt::Domain::BLOCK_RESIZE_BYTES);
		};
		catch {
			$self->throw("Failed to resize $path attached to $self->{name}.");
		};
	}

	return 1;
}

sub activate_disks
{
	my $self = shift;

	my $ret = 1;
	my @disks = $self->get_disks();

	foreach my $disk (@disks) {
		$ret &= $disk->activate();
	}

	return $ret;
}

sub deactivate_disks
{
	my $self = shift;

	my $ret = 1;
	my @disks = $self->get_disks();

	foreach my $disk (@disks) {
		$ret &= $disk->deactivate();
	}

	return $ret;
}

sub get_vm_by_name
{
	my ($class, $name) = @_;

	my $vm = $class->new(name => $name);

	my $config;
	try {
		$config = $vm->get_pcs_attr(type => 'meta', key => 'config_last_updated');
	};

	return undef if ! defined($config);
	return $vm;
}

sub get_name
{
	my $self = shift;

	return $self->{name};
}

sub get_start_time
{
	my $self = shift;

	my $uuid = $self->libvirt_get_uuid();

	my @pid = pid_find("qemu-kvm.*-uuid $uuid");

	if (@pid > 1) {
		$self->throw("More than one process running with UUID $uuid.");
	}
	elsif (!@pid) {
		$self->throw("Cannot find PID of UUID $uuid.");
	}

	my $filename = "/proc/$pid[0]/.";
	my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($filename);

	return $mtime;
}

# TODO: support returning ISOs which show up as $source->{source}->{file}
sub get_disks
{
	my $self = shift;

	return grep { ref($_) !~ /Removable/ } $self->find_devices('disk');
}

sub get_disk_qty
{
	my $self = shift;

	return scalar($self->get_disks());
}

sub get_drbd_disks
{
	my $self = shift;

	my @disks = $self->get_disks();

	my @drbds;
	foreach my $disk (@disks) {
		while (defined($disk)) {
			if (ref($disk) eq 'ZHive::Device::Disk::DRBD') {
				push(@drbds, $disk);
				last;
			}
			else {
				$disk = $disk->get_ll_dev();
			}
		}
	}

	return @drbds;
}

sub get_pcs_attr
{
	my ($self, %opts) = @_;

	return ZHive::Pacemaker->resource_attr(%opts, resource => $self->get_name());
}

sub get_next_disk_letter
{
	my ($self, $bus) = @_;

	if (! defined($bus)) {
		$self->throw("You must pass a bus for which to get the next disk letter.");
	}

	my %bus_prefix = (
		ide		=> 'hd',
		scsi	=> 'sd',
		virtio	=> 'vd'
	);

	my $bus_prefix = $bus_prefix{$bus};

	# Assume SCSI if the bus is unknown
	$bus_prefix //= 'sd';

	# 1. Find all of the disks with the same bus type.
	# 2. Get their target dev (e.g. sda).
	# 3. Cut off the prefix (leaving the suffix "a").
	# 4. Convert the suffix to an integer and sort.
	# 5. Walk the sorted list to find the first gap.
	# 6. Return
	my @twigs = $self->get_twig()->first_child('devices')->children('disk');
	my @targets = map { $_->first_child('target')->att('dev') } @twigs;
	@targets = grep { /^$bus_prefix/ } @targets;
	@targets = map { atoi26(substr($_, length($bus_prefix))) } @targets;
	@targets = sort { $a <=> $b } @targets;

	my $next = 1;
	foreach my $n (@targets) {
		last if $n != $next;
		$next++;
	}

	return $bus_prefix . itoa26($next);
}

sub get_disk_paths
{
	my $self = shift;

	my @paths;
	my @twigs = $self->get_twig()->first_child('devices')->children('disk');
	foreach my $twig (@twigs) {
		my $source_twig = $twig->first_child('source');
		if ($source_twig) {
			my $path = $source_twig->att('dev');
			push(@paths, $path) if $path;
		}
	}

	return @paths;
}

## check_disk_cache_mode
## Returns a list of disk target devices whose driver cache is not
## set to the expected value.
sub check_disk_cache_mode
{
	my ($self, %opts) = @_;

	my $expected = $opts{expected};
	if (! defined($expected)) {
		$self->throw("check_disk_cache_mode requires 'expected' parameter.");
	}

	my @failures;
	my @twigs = $self->get_twig()->first_child('devices')->children('disk');
	foreach my $twig (@twigs) {

		# Skip CD-ROM devices
		my $device_attr = $twig->att('device');
		if (defined($device_attr) && $device_attr eq 'cdrom') {
			next;
		}

		my $target = $twig->first_child('target');
		my $dev = defined($target) ? $target->att('dev') : 'unknown';

		my $driver = $twig->first_child('driver');
		if (! defined($driver)) {
			push(@failures, $dev);
			next;
		}

		my $cache = $driver->att('cache');
		if (! defined($cache) || $cache ne $expected) {
			push(@failures, $dev);
		}
	}

	return @failures;
}

sub has_luks
{
	my $self = shift;

	my @disks = $self->get_disks();
	foreach my $disk (@disks) {
		if (ref($disk) eq 'ZHive::Device::Disk::DM::LUKS') {
			return 1;
		}
	}

	return 0;
}

sub status
{
	my $self = shift;

	my $crm_mon = ZHive::Pacemaker->crm_mon();
	my $status = $crm_mon->{resources}->{resource};
	delete($status->{$_}) foreach
		grep { $status->{$_}->{resource_agent} !~ /^ocf:+zhive:vm-drbd/ } keys(%$status);

	if (defined($self) && ref($self)) {
		$status = $status->{$self->get_name()};
		$self->{_status} = $status;

		return _fix_status_if_failed($status);
	}

	foreach my $key (keys(%$status)) {
		$status->{$key} = _fix_status_if_failed($status->{$key});
	}

	return $status;
}

# If a VM is failed, we cannot trust its running state. As such,
# we need to query its state on each hypervisor using libvirt.
sub _fix_status_if_failed
{
	my $status = shift;

	if ($status->{failed} eq 'false') {
		return $status;
	}

	$status->{active} = 'false';
	$status->{role} = 'Stopped';
	$status->{node} = '';
	$status->{nodes_running_on} = 0;

	my $is_active;

	my $vm = ZHive::VM->new(name => $status->{id});
	my @hvs = ZHive::HV->list(online => ['true'], name => ['@all']);

	foreach my $hv (@hvs) {
		my $hv_name = $hv->get_name();

		if ($hv_name eq hostname()) {
			$is_active = $vm->is_active();
		}
		else {
			my $req = ZHive::API::Request->new(host => $hv_name);
			my $r_vm = $req->add($vm);
			$is_active = $r_vm->is_active();
			async_send_requests($req);
			$is_active = $req->result($is_active);
		}

		if ($is_active) {
			$status->{active} = 'true';
			$status->{role} = 'Started';
			$status->{node} = $hv_name;
			$status->{nodes_running_on} += 1;
		}
	}

	return $status;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub get_xml
{
	my $self = shift;

	my $xml = $self->SUPER::get_xml();

	$xml //= $self->libvirt_get_xml();

	return $xml;
}

sub get_twig
{
	my $self = shift;

	my $twig = $self->SUPER::get_twig();

	if (! defined($twig)) {
		$self->libvirt_get_xml();
		$twig = $self->SUPER::get_twig();
	}

	return $twig;
}

# ZHive::Object::XML calls Storable::dclone which breaks libvirt domain objects
# so remove _dom and put it back later.
sub TO_JSON
{
	my $self = shift;

	my $dom = delete($self->{_dom});

	my $ret = $self->SUPER::TO_JSON();

	$self->{_dom} = $dom if defined($dom);

	return $ret;
}

################################################################################
### Overloadable Methods #######################################################
################################################################################

sub delete
{
	my ($self, %args) = @_;

	my $ret = _pcs_resource($args{cib}, 'delete', $self->get_name());

	return $ret;
}

sub get_disk_hosts
{
	my $self = shift;

	my %disk_hosts;
	foreach my $disk ($self->get_disks()) {
		$disk_hosts{$_}++ foreach ( $disk->get_hosts() );
	}

	return keys(%disk_hosts);
}

sub libvirt_get_xml
{
	my $self = shift;

	my $dom = $self->_sysvirt_dom();

	my $xml;
	try {
		$xml = $dom->get_xml_description();
	};
	catch {
		$self->throw("Unable to get XML description for $self->{name}");
	};

	$self->set_xml($xml);

	return $xml;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _valid_filters
{
	my @true_false = ( qw(true false) );
	my @role = ( qw(Started Stopped Migrating) );

	return {
		active => { map { $_ => 1 } @true_false },
		blocked => { map { $_ => 1 } @true_false },
		failed => { map { $_ => 1 } @true_false },
		managed => { map { $_ => 1 } @true_false },
		orphaned => { map { $_ => 1 } @true_false },
		role => { map { $_ => 1 } @role },
	}
}

sub _pcs_resource
{
	my ($cib, @args) = @_;

	$cib //= 'ZHive::Pacemaker';

	$cib->pcs('resource', @args);

	return 1;
}

sub _assignment_clear_reason
{
	my ($assignments, $reason) = @_;

	# delete all <reason> entries for all hosts
	foreach my $h (keys %$assignments) {
		foreach my $r (keys %{ $assignments->{$h} }) {
			if ($r eq $reason) {
				delete $assignments->{$h}->{$r};
			}
		}
	}

	return $assignments;
}

sub _assignment_update
{
	require JSON;

	my ($self, $assignments, $cib) = @_;

	my %strongest_reason;
	my %strongest_score;
	foreach my $h (keys %$assignments) {
		foreach my $r (keys %{ $assignments->{$h} }) {
			$strongest_reason{$h} //= $r;
			$strongest_score{$h} //= $assignments->{$h}->{$r};
			if (int(abs($strongest_score{$h})) < int(abs($assignments->{$h}->{$r}))) {
				$strongest_reason{$h} = $r;
				$strongest_score{$h} = $assignments->{$h}->{$r};
			}
		}
	}

	my $res_constraints = $cib->location_info();
	if (defined($res_constraints->{$self->get_name()})) {
		$res_constraints = $res_constraints->{$self->get_name()};
	}

	foreach my $h (keys %$assignments) {
		if (!keys %{ $assignments->{$h} }) {
			if (defined($res_constraints->{$h}->{id})) {
				$cib->pcs(qw/constraint remove/, $res_constraints->{$h}->{id});
			}
			delete $assignments->{$h};
		}
	}

	my $name = $self->get_name();
	foreach my $h (keys %strongest_reason) {
		$cib->pcs(qw/constraint location add/,
			"$strongest_reason{$h}_$name", $name, $h, $strongest_score{$h});
	}

	$cib->pcs(qw/resource meta/, $name, 'assignments=' . JSON::to_json($assignments));
}

sub _update_config_date
{
	my ($self, %opts) = @_;
	$opts{location} //= hostname();
	$opts{cib} //= 'ZHive::Pacemaker';

	return $opts{cib}->pcs(qw/resource update/, $self->get_name(),
		'meta', "config_last_updated=$opts{location}," . time());
}

sub config_sync
{
	my $self = shift;

	my $last_updated = $self->get_pcs_attr(type => 'meta', key => 'config_last_updated');
	my ($location, $pcs_mod_epoch) = split(',', $last_updated);

	my $force_update = 0;

	if (! defined($last_updated)) {
		#print STDERR "Warning: config_last_updated not populated. for $self->{name}\n";
		$force_update = 1;
	}
	if (! defined($location)) {
		#print STDERR "Warning: config_last_updated location not populated. for $self->{name}\n";
		$force_update = 1;
	}
	if (! defined($pcs_mod_epoch)) {
		#print STDERR "Warning: config_last_updated epoch not populated for $self->{name}.\n";
		$force_update = 1;
	}

	if ($force_update) {
		$location = $self->locate();

		if (! defined($location)) {
			$self->throw("Cannot find the last updated location for $self->{name}.");
		}

		$self->_update_config_date(location => $location);
		$pcs_mod_epoch = time();
	}

	my $config = ZHive::Config->paths->libvirt->qemu() . "/$self->{name}.xml";

	my $config_mod_epoch;
	if (-e $config) {
		my ($dev,$ino,$mode,$nlink,$uid,$gid,$rdev,$size,$atime,$mtime,$ctime,$blksize,$blocks) = stat($config);
		$config_mod_epoch = $mtime;

		if ($pcs_mod_epoch <= $config_mod_epoch) {
			return 2;
		}
	}

	if ($location ne hostname() && ZHive::HV->list(online => ['true'], name => [$location])) {
			my $req = ZHive::API::Request->new(host => $location);
			my $r_vm = $req->add($self);
			my $xml = $r_vm->libvirt_get_xml();
			async_send_requests($req);
			$xml = $req->result($xml);

			# Indicate to zhive-configd that it should not update config_last_updated.
			if (open(my $fh, '>', ZHive::Config->paths->libvirt->qemu() . "/$self->{name}.xml.config_sync")) {
				close($fh);
			}
			$self->libvirt_define($xml);
	}

	return 1;
}

sub _device_twig_list
{
	my $self = shift;

	my $twig = $self->get_twig();
	$twig = $twig->root();

	my @devices;
	foreach my $devices ($twig->children('devices')) {
		foreach my $device ($devices->children()) {
			push(@devices, $device);
		}
	}

	return @devices;
}

sub _sysvirt_dom
{
	my $self = shift;

	my $virt = ZHive::libvirt(1);

	try {
		$self->{_dom} = $virt->get_domain_by_name($self->get_name());
	};
	catch {
		$self->throw("Couldn't obtain domain object for $self->{name}.");
	};

	return $self->{_dom};
}

1;
__END__

=head1 NAME

ZHive::VM - Manage virtual machine objects


=head1 SYNOPSIS

    use ZHive::VM;

    $vm = ZHive::VM->get_vm_by_name($vm_name);


=head2 Parent

L<ZHive::Object::XML>


=head2 Methods

=over 4

=item my $vm = ZHive::VM->add_from_snapshot(I<%opts>);

Creates a L<ZHive::VM> object from a snapshots, assuming the VM does
not already exist.

Options:

=over 4

=item B<snapshot> I<$snapshot>

The L<ZHive::VM::Snapshot> object used to create a new VM

=item B<name> I<$name>

The name of the new L<ZHive::VM>

=back


=item ZHive::VM->list(I<%filters>);

Returns an array of L<ZHive::VM> objects given the provided filters.

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> I<@names>

Filters based on VM names. Supports groups

=item B<location> I<@locations>

Filters based on the hypervisors on which VMs are running

=item B<assignment> I<@assignments>

Filters based on the hypervisor to which VMs are assigned

=item B<active> I<@bool>

Whether or not VMs are active. Takes ['true'] or ['false']

=item B<failed> I<@bool>

Whether or not VMs are failed. Takes ['true'] or ['false']

=item B<managed> I<@bool>

Whether or not VMs are managed. Takes ['true'] or ['false']

=item B<blocked> I<@bool>

Whether or not VMs are blocked. Takes ['true'] or ['false']

=item B<orphaned> I<@bool>

Whether or not VMs are orphaned. Takes ['true'] or ['false']

=item B<role> I<@roles>

The role of VMs.

Roles:

=over 4

=item I<Started>

=item I<Stopped>

=item I<Migrating>

=back

=item B<failure_reason> I<@reasons>

Filter based on the failure reason for VMs. Only applicable if VM(s) are failed.

=back


=item $vm->assign(I<%opts>);

Assign $vm to a hypervisor.

Options:

=over 4

=item B<host> I<host>

Assign $vm to I<host>.

=item B<reason> I<reason>

Assign $vm to I<host> for I<reason>. Default is C<migrate>

=item B<score> I<score>

Set the integer score for the I<reason>. The higher the absolute value
of the score, the more weight it carries. Negative values indicate that
you do not wish the VM to run on I<host>. C<INFINITY> and C<-INFINITY>
can also be used. Default is 100

=item B<clear> I<1>|I<0>

Clear the assignments for I<reason>. Default is 0

=item B<clear-all> I<1>|I<0>

Clear all assignments for $vm. Defaults is 0

=back

Returns 1 on success and throws on failure


=item my $assignments = $vm->get_assignments();

Returns a hashref of cluster assignments for $vm


=item $vm->enable(I<%opts>);

Enable $vm, allowing it to start.

Options:

=over 4

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to enable
$vm as part of a transaction.

=back


=item $vm->disable(I<%opts)>;

Disable $vm, resulting in ZHive issuing a shutdown.

Options:

=over 4

=item B<destroy> I<1>|I<0>

Disable and force-stop the VM instead of gracefully shutting it down. Default is 0

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to disable
$vm as part of a transaction.

=back


=item $vm->destroy(I<%opts>);

Disable and force-stop $vm. Same as $vm->disable(destroy => 1). I<%opts>
is passed to $vm->disable(I<%opts>).


=item $vm->reboot();

Reboot $vm.


=item $vm->reset();

Reset $vm.


=item $vm->manage(I<%opts>);

Set $vm to be managed by Pacemaker.

Options:

=over 4

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to
enable $vm as part of a transaction.

=back


=item $vm->unmanage(I<%opts>);

Set $vm to not be managed by Pacemaker.

Options:

=over 4

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to
enable $vm as part of a transaction.

=back


=item $vm->cleanup(I<%opts>);

Cleans up $vm, clearing all failed states.

Options:

=over 4

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to enable
$vm as part of a transaction.


=item B<enable> I<1>|I<0>

Enable the VM when cleaning its state. Default is 0


=item B<disable> I<1>|I<0>

Disable the VM when cleaning its state. Default is 0

=back


=item my $location = $vm->locate();

Returns the running location of $vm. If $vm is not running, returns undef.


=item $vm->is_defined();

Returns 1 if $vm has a defined libvirt XML, otherwise returns 0.


=item $vm->is_active();

Query the machine's running state on the local hypervisor. Returns 1 if
it is running, 0 if not.

In this sense, running means that it is loaded in libvirt sufficient to
manipulate devices.


=item my $state = $vm->state(I<$text>);

Returns the state of $vm. If $text is set to 1, returns a more detailed
description.


=item my $state_reason = $vm->state_reason(I<$text>);

Returns the textual enum reason for the state of $vm. If $text is set
to 1, returns a detailed textual description.


=item my $status = $vm->status();

Returns a hashref of status information for $vm returned from
ZHive::Pacemaker->crm_mon();


=item my $ret = $vm->config_sync();

Synchronizes the VM configuration from Pacemaker metadata to the local libvirt
XML file. Compares the last configuration update timestamp stored in Pacemaker
with the local XML file modification time. If the Pacemaker version is newer,
retrieves the updated configuration from the hypervisor where the VM was last
updated.

Returns 2 if the local config is already up-to-date, 1 if successfully synchronized.


=item $vm->delete(I<%opts>);

Delete $vm. When a VM is deleted, its XML is back up to
/var/lib/zhive/shared/snapshots/xml/<date>_deleted_<vm_name>.xml
and each attached DRBD lower-level device is renamed to
<date>_deleted_<name>.

Options:

=over 4

=item B<cib> I<$cib>

I<$cib> is a L<ZHive::Pacemaker::CIB> object which can be passed to
enable $vm as part of a transaction.

=back


=item $vm->libvirt_create();

Start $vm. Connects to libvirt directly. Returns 1 on success,
otherwise throws.


=item $vm->libvirt_shutdown();

Shutdown $vm. Connects to libvirt directly. Returns 1 on success,
otherwise throws.


=item $vm->libvirt_destroy();

Destroy $vm. Connects to libvirt directly. Returns 1 on success,
otherwise throws.


=item $vm->libvirt_suspend();

Suspend execution of $vm. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_resume();

Resume execution of $vm. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_reboot();

Reboot $vm. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_reset();

Reset $vm. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_migrate(I<$dest>[, I<$opts>]);

Migrate $vm to I<$dest>. Connects to libvirt directly. Note that you need
to make sure all devices associated with $vm are active and available
on I<$dest> prior to migration. I<$opts> is a collection of
L<Sys::Virt::Domain> migrate options or'd together. See "MIGRATE
OPTIONS" in L<Sys::Virt::Domain> for more information. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_undefine();

Undefine $vm from libvirt. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_define(I<$xml>);

Define $vm with I<$xml>. Connects to libvirt directly. Returns 1 on
success, otherwise throws.


=item $vm->libvirt_update_device([I<$opts>, ]I<$device>);

Update I<$device> attached to $vm. This method uses the modified XML
of I<$device>. See the perldoc for the appropriate L<ZHive::Device>::*
object for methods used to update device definitions.

Options:

=over 4

=item B<config_only> I<1>|I<0>

Only update the config.

=back


=item my $xml = $vm->libvirt_get_xml();

Returns the libvirt XML definition of $vm.


=item my $uuid = $vm->libvirt_get_uuid();

Get the UUID of $vm. Connects to libvirt directly. Returns the UUID on
success, otherwise throws.


=item $vm->libvirt_set_vcpus([I<$opts>, ]I<$vcpus>);

Set the number of virtual CPUs to I<$vcpus>.

Options:

=over 4

=item B<config_only> I<1>|I<0>

Only update the config. Default is 0.

=back


=item $vm->libvirt_set_memory([I<$opts>, ]I<$memory>);

Set the memory to I<$memory>. Units is MiB.

Options:

=over 4

=item B<config_only> I<1>|I<0>

Only update the config. Default is 0.

=back


=item $vm->libvirt_disconect();

Disconnect $vm's handle to Libvirt.


=item my $memory = $vm->get_memory();

Returns the currently set memory. Uses the inactive config.


=item $vm->set_memory(I<$memory>);

Set the memory to I<$memory>. Units is MiB.

Note: Only the Twig is updated; you must call $vm->commit_xml() to save
changes. Updates the inactive config.


=item my $memory_max = $vm->get_max_memory();

Returns the currently set maximum memory. Uses the inactive config.


=item $vm->set_max_memory(I<$memory>);

Set the maximum memory to I<$memory>. Units is MiB.

Note: Only the Twig is updated; you must call $vm->commit_xml() to save
changes. Updates the inactive config.


=item my $vcpus = $vm->get_vcpus();

Returns the currently set vcpus. Uses the inactive config.


=item $vm->set_vcpus(I<$memory>);

Set the vcpus to I<$vcpus>.

Note: Only the Twig is updated; you must call $vm->commit_xml() to save
changes. Updates the inactive config.


=item my $vcpus_max = $vm->get_max_vcpus();

Returns the currently set maximum vcpus. Uses the inactive config.


=item $vm->set_max_vcpus(I<$vcpus>);

Set the maximum vcpus to I<$vcpus>.

Note: Only the Twig is updated; you must call $vm->commit_xml() to save
changes. Updates the inactive config.


=item $vm->set_boot_order->(I<@devices>);

Set the boot order for $vm using I<@devices>. Boot order is set in
array order. I<@devices> is an array of L<ZHive::Device>::* objects.
Devices that do not support a boot order will silently ignore the setting.

Note: Only the Twig is updated; you must call $vm->commit_xml() to save
changes. Updates the inactive config.


=item $vm->commit_xml();

Commits any changes made to the Twig/XML for $vm. Any changes made to
devices using $vm->find_devices() will be commited using this method.


=item my $boot_type = $vm->get_boot_type();

Returns 'hd' if no boot order is set for $vm and returns 'bootorder'
if a boot order is set.


=item my @devices = $vm->find_devices(I<$type>, I<@filters>);

Returns a list of L<ZHive::Device>::* objects of I<$type> filtered
by I<@filters>. I<$type> is the type of device, such as disk or
interface. If you wish to find devices of all types, I<$type> can be
set to undef. I<@filters> is in the format [I<dot_hash>=]I<value>.


=item $vm->update_devices([I<$opts>, ]I<@devices>);

Update the entry of each device in I<@devices> in $vm. This calls
libvirt_update_device on each device.

Options:

=over 4

=item B<config_only> I<1>|I<0>

Only update the config.

=back


=item $vm->update_device(I<@args>);

Alias for $vm->update_devices(I<@args>);


=item $vm->attach_devices(I<@devices>);

Attach each device in I<@devices> to $vm. I<@devices> is an array
of L<ZHive::Device>::* objects.


=item $vm->attach_device(I<@devices>);

Alias for $vm->attach_devices(I<@devices>);


=item $vm->detach_devices(I<@devices>);

Detach each device in I<@devices> from $vm. I<@devices> is an array of
L<ZHive::Device>::* objects.


=item $vm->detach_device(I<@devices>);

Alias for $vm->detach_devices(<@devices>);


=item my $vm = ZHive::VM->import_xml(I<$xml>, I<@devices>);

Define and import new L<ZHive::VM> object using I<$xml>. I<$xml>
can be either text or an L<XML::Twig> object. I<@devices> is a list
L<ZHive::Device>::* objects.


=item $vm->snapshot(I<%opts>);

Snapshot each disk attached to $vm.

Options:

=over 4

=item B<date> I<date>

Date used for the snapshot, must be a L<ZHive::Date> object if defined.

=item B<tag> I<tag>

Tag to use for the snapshots. Default is C<manual>.

=item B<pause> I<1>|I<0>

Pause the VM during snapshot. Default is 1

=back


=item $vm->refresh_disks();

Send a resize request to the attached disks and send a size update to $vm.


=item $vm->activate_disks();

Activate each disk attached to $vm.


=item $vm->deactivate_disks();

Deactivate each disk attached to $vm.


=item my $vm = ZHive::VM->get_vm_by_name(I<$vm_name>);

Returns a L<ZHive::VM> object of the name I<$vm_name> if it exists,
otherwise returns undef.


=item my $vm_name = $vm->get_name();

Returns the name of $vm.


=item my $start_time = $vm->get_start_time();

Returns the Unix time that the QEMU process launched by libvirt was
started. Note that this resets on migration since it is a new process.


=item my @disks = $vm->get_disks();

Returns an array of L<ZHive::Device::Disk>::* objects that are
attacked to $vm.


=item my $qty = $vm->get_disk_qty();

Returns the number of disks that are attached to $vm.


=item my @drbds = $vm->get_drbd_disks();

Returns an array of L<ZHive::Device::Disk::DRBD> objects. If there
are disks attached to $vm that are not DRBDs but have a lower level device
of a DRBD (Such as LUKS), the lower level DRBD device will be returned.


=item my @hosts = $vm->get_disk_hosts();

Returns the names of hosts on which $vm's disks reside.


=item $bool = $vm->has_luks();

Returns 1 if any disks are L<ZHive::Device::Disk::DM::LUKS> volumes,
otherwise returns 0.


=item my $xml = $vm->get_xml();

Returns the cached libvirt XML definition of $vm. Use libvirt_get_xml()
to referesh the cache. Internally, get_xml() uses the parent class
L<ZHive::Object::XML>::get_xml() which maintains the cache inside
of an L<XML::Twig::Elt> object.


=item my $twig = $vm->get_twig();

Returns the cached L<XML::Twig::Elt> object for $vm. If there is
no cache, retrieves the XML from libvirt_get_xml and then gets the
L<XML::Twig::Elt>.


=item my $value = $vm->get_pcs_attr(I<%opts>);

Returns the value of a crm attribute of $vm given a type and key.

Options:

=over 4

=item B<type> I<meta>|I<op>|I<util>|I<instance>

Type of attribute to obtain.

=item B<key> I<key>

The I<key> of the provided type. Available keys depend on the I<type>
you choose.

=back

I<Example>: my $config = $vm->get_pcs_attr(type => 'instance', key => 'config');


=item my $disk_letter = $vm->get_next_disk_letter(I<$bus>);

Given I<$bus>, return the first unused disk letter for that bus. For
example, if C<sdb> is present but C<sda> is not, returns C<sda>.


=item my @paths = $vm->get_disk_paths();

Returns a list of the disk paths attached to $vm.


=item my @failures = $vm->check_disk_cache_mode(I<%opts>);

Returns a list of disk target device names (e.g. C<vda>, C<sdb>) whose
driver cache mode does not match the expected value. CD-ROM devices are
excluded from the check. Disks without a C<< <driver> >> element are
included in the returned list.

Options:

=over 4

=item B<expected> I<$cache_mode>

The expected cache mode (e.g. C<none>). Required.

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
