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

package ZHive::Device::Disk::DRBD;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::API::Request;
use ZHive::Common qw/popen popen3 randbytes_base64 option_filter zhive_mkdir zhive_write/;
use ZHive::Config;
use ZHive::Corosync;
use ZHive::Date;
use ZHive::Exception;
use ZHive::Object::XML;
use ZHive::Template;

use Sys::Hostname;
use IO::Select;
use Socket;
use POSIX;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
		hosts	=> 'ARRAY',
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (!defined($args{name})) {
		if (defined($args{minor})) {
			try { 
				$args{name} = _drbdadm('sh-resource', "minor-$args{minor}");
				chomp($args{name});
			};
			catch {
				throw("Cannot find name for DRBD: minor=$args{minor}, path=$args{path}");
			};
		}
		elsif (defined($args{path})) {
			if ($args{path} =~ m!/dev/drbd/by-res/(.*)$!) {
				$args{name} = $1;
			}
			else {
				throw("Cannot determine DRBD name from path $args{path}");
			}
		}
		else {
			throw("Cannot find DRBD name; path, name, or minor is required.", data => \%args);
		}
	}

	my $name = $args{name};

	$args{major} = 147;

	$class->SUPER::new(%args, path => "/dev/drbd/by-res/$name");
}

sub add_from_snapshot
{
	my ($class, $opts, $new_name) = @_;

	if ($class->list({ quiet => 1 }, name => [$new_name])) {
		throw("The DRBD $new_name already exists.\n");
	}

	my @hosts = keys(%{ $opts->{config}->{host} });
	my %hosts;
	my %reqs;
	foreach my $host (@hosts) {
		my $ll_dev_path = $opts->{config}->{host}->{$host}->{volume}->{disk}->{'#PCDATA'};
		my $snap_path = ZHive::Device::Disk::get_snapshot_path(date => $opts->{snap_date}, tag => $opts->{snap_tag},
			path => $ll_dev_path);

		if ($host eq hostname()) {
			my $ll_dev_snap = ZHive::Device::Disk->detect(path => $snap_path);
			$hosts{$host} = $ll_dev_snap->snapshot(name => $new_name);
		}
		else {
			$reqs{$host}->{req} = ZHive::API::Request->new(host => $host);
			$reqs{$host}->{ll_dev_snap} = $reqs{$host}->{req}->add('ZHive::Device::Disk')->detect(path => $snap_path);
			$reqs{$host}->{ll_dev} = $reqs{$host}->{req}->add($reqs{$host}->{ll_dev_snap})->snapshot(name => $new_name);
		}
	}

	try {
		async_send_requests(map { $reqs{$_}->{req} } keys(%reqs));
	};
	catch {
		$@->throw();
	};

	foreach my $host (keys(%reqs)) {
		$hosts{$host} = $reqs{$host}->{req}->result($reqs{$host}->{ll_dev})->api_obj();
	}

	my $drbd = __PACKAGE__->add_res(name => $new_name, hosts => \%hosts);

	undef(%reqs);
	foreach my $host (@hosts) {
		if ($host eq hostname()) {
			$drbd->up();
		}
		else {
			$reqs{$host} = ZHive::API::Request->new(host => $host);
			$reqs{$host}->add($drbd)->up();
		}
	}

	async_send_requests(map { $reqs{$_} } keys(%reqs));

	return $drbd;
}

# TODO: get_next_minor/port needs to be locked per host
sub add_res
{
	my ($class, %opts) = @_;

	if (ref($class)) {
		throw("add_res must be called as a class, not as an object.");
	}

	my (%requests, %hostinfo, %drbds_existing);
	foreach my $host (keys %{ $opts{hosts} }) {
		my $req = ZHive::API::Request->new(host => $host);
		my $drbd_class = $req->add($class);

		if ($opts{overwrite}) {
			# First attempt to see if the DRBD already exists.
			$req->options(ignore_undef_objects => 1);
			$drbds_existing{$host}->{obj} = $drbd_class->get_drbd_by_name($opts{name});
			$drbds_existing{$host}->{port} = $drbds_existing{$host}->{obj}->get_port();
			$drbds_existing{$host}->{minor} = $drbds_existing{$host}->{obj}->get_minor();
		}

		$requests{$host} = $req;

		$hostinfo{$host} = {
				ll_dev	=> $req->add($opts{hosts}->{$host})->get_path(),
				# TODO: Address should be taken from ZHive->get_drbd_local_ip or something.
				address	=> inet_ntoa([ gethostbyname($host) ]->[4])
			};

		# We must double nest iteration over $opts{hosts} because we need the minors
		# for each host as defined in the resource files on each host in order to choose
		# a minor that does not conflict anywhere.
		# For example, if hv1 has device-minor:hv2:5 in one resource, but hv2 believes that
		# device-minor 5 is available, then adding that in a new resource definition on hv1
		# would cause a problem like the following:
		#  drbd.d/test-2.res:7: conflicting use of device-minor 'device-minor:hv2:5' ...
		#  drbd.d/test-1.res:7: device-minor 'device-minor:hv2:5' first used here.
		foreach my $h (keys %{ $opts{hosts} }) {
			$hostinfo{$host}->{minor}->{$h} = $drbd_class->get_next_minor($h);
			$hostinfo{$host}->{port}->{$h} = $drbd_class->get_next_port($h);
		}
	}

	async_send_requests(values %requests);

	my (%best_port, %best_minor);
	foreach my $host (keys %hostinfo) {
		my $req = $requests{$host};
		$hostinfo{$host}->{ll_dev} = $req->result($hostinfo{$host}->{ll_dev});

		# Use existing minor/port if the DRBD exists.
		if ($opts{overwrite} && $req->result($drbds_existing{$host}->{obj})) {
			$best_port{$host} = $req->result($drbds_existing{$host}->{port});
			$best_minor{$host} = $req->result($drbds_existing{$host}->{minor});
			next;
		}

		# Resolve the next port/minor issue described above.
		my ($port, $minor) = (-1, -1);
		foreach my $h (keys %{ $opts{hosts} }) {
			my $p = ZHive::API::Request->result($hostinfo{$h}->{port}->{$host});
			my $m = ZHive::API::Request->result($hostinfo{$h}->{minor}->{$host});

			$port = $p if $p > $port;
			$minor = $m if $m > $minor;
		}

		$best_port{$host} = $port;
		$best_minor{$host} = $minor;
	}

	# Assign the best ports that we found above.
	foreach my $host (keys %{ $opts{hosts} }) {
		$hostinfo{$host}->{port} = $best_port{$host};
		$hostinfo{$host}->{minor} = $best_minor{$host};
	}

	my $secret = randbytes_base64(32);
	$secret =~ tr![/=\+]+!!d;
	$secret = substr($secret, 0, 40);

	my $hosts = delete($opts{hosts});
	foreach my $host (keys %$hosts) {
		my $req = ZHive::API::Request->new(host => $host);
		my $drbd_class = $req->add($class);

		$requests{$host} = $req;

		$drbd_class->_write_res(%opts, hosts => \%hostinfo, secret => $secret);
	}

	async_send_requests(values %requests);

	return $class->new(name => $opts{name});
}

sub delete
{
	my ($self, %opts) = @_;

	$opts{tag} //= 'deleted';

	my $localhost = hostname();

	my %reqs;
	foreach my $host ($self->get_hosts()) {
		next if $opts{local} && $host ne $localhost;

		$reqs{$host} //= ZHive::API::Request->new(host => $host);
		my $drbd_api = $reqs{$host}->add($self);
		my $ll_dev_api = $drbd_api->get_ll_dev();

		$drbd_api->down();

		$ll_dev_api->rename(%opts);
		$ll_dev_api->deactivate();
		$drbd_api->_delete_res();
	}

	async_send_requests(values(%reqs));

	return 1;
}

sub init
{
	my $self = shift;

	_drbdadm(qw/-- --force wipe-md/, $self->{name});

	_drbdadm(qw/-- --force --peer-max-bio-size 1M/,
			'--al-stripes', ZHive::Config->drbd->al_stripes(),
			'--al-stripe-size-kB', ZHive::Config->drbd->al_stripe_size_kb(),
			'create-md', $self->{name},
	);

	return 1;
}

sub resize
{
	my ($self, $size) = @_;

	my $status = $self->status();

	if ($status->{cstate} ne 'Connected') {
		$self->throw("DRBD $self->{name} is not Connected, cannot resize.");
	}
	if ($status->{disk} ne 'UpToDate' || $status->{pdsk} ne 'UpToDate') {
		$self->throw("DRBD $self->{name} is not UpToDate/UpToDate, cannot resize.");
	}

	if (defined($size)) {
		if ($size !~ m!^\+?\d+[bskmgtpe]?!) {
			$self->throw("Incorrect size format ($size), will not resize.");
		}

		my @reqs;
		foreach my $host ($self->get_hosts()) {
			my $req = ZHive::API::Request->new(host => $host);
			$req->add($self)->get_ll_dev()->resize($size);
			push @reqs, $req;
		}

		async_send_requests(@reqs);
	}

	my $secondary = 0;
	if ($status->{role} eq 'Secondary' && $status->{peer} eq 'Secondary') {
		$secondary = 1;
		$self->primary();
	}

	my $error = 0;
	try {
		_drbdadm('--',
				'--al-stripes', ZHive::Config->drbd->al_stripes(),
				'--al-stripe-size-kB', ZHive::Config->drbd->al_stripe_size_kb(),
				'--assume-clean', 'resize', $self->{name},
		);
	};
	catch {
		$error = $@;
	};

	if ($secondary) {
		$self->secondary();
	}

	if ($error) {
		$error->throw();
	}

	return 1;
}

sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_tag = delete($filters{snap_tag});
	my $snap_name = delete($filters{snap_name});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});

	if ($snap_date && ! ref($snap_date)) {
		$snap_date = ZHive::Date->new(date => $snap_date);
	}
	if ($snap_date_min && ! ref($snap_date_min)) {
		$snap_date_min = ZHive::Date::Partial->new(date => $snap_date_min);
	}
	if ($snap_date_max && ! ref($snap_date_max)) {
		$snap_date_max = ZHive::Date::Partial->new(date => $snap_date_max);
	}

	my $is_snapshot = (
		$class eq __PACKAGE__ . '::Snapshot' ||
		defined($snap_date) ||
		defined($snap_date_min) ||
		defined($snap_date_max) ||
		defined($snap_tag) ||
		defined($snap_name)
	);

	my $c = __PACKAGE__;
	if ($is_snapshot) {
		$c .= '::Snapshot';
	}

	my @drbds = $c->_get_drbds();

	# sh_status runs drbdadm sh-status; defer until needed (not used in snapshot path)
	my $status;

	my $drbd;
	foreach my $d (@drbds) {
		my $name = $d->get_name();

		my @snapshot = eval { ZHive::Device::Disk::_snapshot_name_parse($name) };
		undef($@);
		if ($is_snapshot) {
			if (scalar(@snapshot) == 3) {
				my $match = ZHive::Device::Disk::_snapshot_name_match({
						date => $snap_date,
						tag => $snap_tag,
						name => $snap_name,
						date_min => $snap_date_min,
						date_max => $snap_date_max
					},
					$name);

				if ($match) {
					$drbd->{$name} = $d;
					my $ll_dev = $d->get_ll_dev();
					if (defined($ll_dev)) {
						$drbd->{$name}->{ll_dev} = $ll_dev->get_path();
					}
				}
			}
			else {
				throw("Failed to parse snapshot name");
			}
		}
		else {
			$status //= sh_status();
			$drbd->{$name} = $status->{$name};
			$drbd->{$name}->{name} = $drbd->{$name}->{res_name};
		}
	}

	my $valid_filters = _valid_filters();
	my $base_groupdir = ZHive::Config->paths->groups() . '/drbd';

	my $h;
	foreach my $filter (keys(%filters)) {

		if ($filter eq 'name') {
			$h->{name} = {
				input => [ keys(%{ { map { $drbd->{$_}->{$filter} => 1 } keys(%$drbd) } }) ],,
				filter => $filters{$filter},
				groupdir => $base_groupdir,
				noun => 'DRBD',
				case_sensitive => 1,
				%$opts
			};
			next;
		}
		if ($filter eq 'll_dev') {
			$h->{ll_dev} = {
				input => [ map { $drbd->{$_}->get_ll_dev()->get_path() } keys(%$drbd) ],
				filter => $filters{$filter},
				groupdir => "$base_groupdir/$filter",
				noun => 'll_dev',
				%$opts
			};
			next;
		}

		# Resolve pool names to ll_dev paths and filter DRBDs
		# whose lower level device is a member of the pool.
		if ($filter eq 'pool') {
			my $z = ZHive->new();
			my @pools = $z->get_pools({ quiet => 1 }, name => $filters{$filter});
			my @vol_paths;
			foreach my $pool (@pools) {
				push(@vol_paths, map { $_->get_path() }
					$pool->lv_list(pool => [$pool->get_name()]));
			}

			$h->{ll_dev} = {
				input => [ map { $drbd->{$_}->{ll_dev} } keys(%$drbd) ],
				filter => \@vol_paths,
				groupdir => "$base_groupdir/ll_dev",
				noun => 'll_dev',
				%$opts,
				quiet => 1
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
			noun => $filter,
			%$opts
		};
	}

	my @ret;
	foreach my $hash (option_filter($h, (values(%$drbd)))) {
		push(@ret, $c->new(name => $hash->{name}));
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

sub status
{
	my $self = shift;

	return sh_status($self->get_name());
}

sub sh_status
{
	my $drbd_name = shift;

	my $drbd_status = _drbdadm('sh-status');

	my ($res, $drbds);
	my $last = 0;
	foreach my $line (split("\n", $drbd_status)) {
		chomp($line);
		next unless length($line);

		my ($var, $val) = split(/=/, $line);
		$var =~ s/^_//;

		if ($var eq 'conf_res_name') {
			# If $drbd_name was passed and we already got the data for
			# $drbd_name, skip processing the rest of $drbd_status
			last if $last;
			next if (defined($drbd_name) && $val ne $drbd_name);

			$res = $val;

			# If the resource is unconfigured, res_name is
			# not populated, but conf_res_name is. Set res_name
			# equal to conf_res_name.
			$drbds->{$res}->{res_name} = $res;
			$last = 1 if defined($drbd_name);
			next;
		}

		if (defined($res)) {
			$drbds->{$res}->{$var} //= $val;
		}
	}

	my $hash = get_drbd_hash();
	foreach my $key (keys(%$drbds)) {
		# Add ll_dev to sh_status
		$drbds->{$key}->{ll_dev} = $hash->{$key}->{host}->{hostname()}->{volume}->{disk}->{"#PCDATA"};
		# Add port to sh_status
		$drbds->{$key}->{port} = $hash->{$key}->{host}->{hostname()}->{address}->{port};
		# Add shared-secret to sh_status
		$drbds->{$key}->{secret} = $hash->{$key}->{section}->{net}->{"shared-secret"};

		# This is a special case where it is locally diskless and up but not connected.
		# In this case, ($drbds->{$key}->{disk} eq ''), so we set it to diskless:
		if ($drbds->{$key}->{disk} eq ''
				&& $drbds->{$key}->{cstate} eq 'Unconfigured'
				&& $drbds->{$key}->{known} eq 'Unconfigured') {
			$drbds->{$key}->{disk} = 'Diskless';
		}

		if ($drbds->{$key}->{disk} eq '') {
			if ($drbds->{$key}->{known} eq 'Unconfigured') {
				$drbds->{$key}->{disk} = 'Unconfigured';
			}
			else {
				$drbds->{$key}->{disk} = 'DUnknown';
			}
		}
		if ($drbds->{$key}->{role} eq '') {
			if ($drbds->{$key}->{known} eq 'Unconfigured') {
				$drbds->{$key}->{role} = 'Unconfigured';
			}
			else {
				$drbds->{$key}->{role} = 'Unknown';
			}
		}
		if ($drbds->{$key}->{pdsk} eq '') {
			$drbds->{$key}->{pdsk} = 'DUnknown';
		}
		if ($drbds->{$key}->{peer} eq '') {
			$drbds->{$key}->{peer} = 'Unknown';
		}
	}

	if (defined($drbd_name)) {
		if (! $drbds->{$drbd_name}) {
			throw("No such DRBD $drbd_name");
		}

		return $drbds->{$drbd_name}
	}

	return $drbds;
}

sub reconnect
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my (%drbds, @drbds, %connect_tries, %up_start_time, %start_time);

	# Defaults
	$opts->{parallel}	//= ZHive::Config->limits->drbd_reconnect->parallel();
	$opts->{max_tries}	//= ZHive::Config->limits->drbd_reconnect->max_tries();
	$opts->{timeout}	//= ZHive::Config->limits->drbd_reconnect->timeout();
	$opts->{up_timeout}	//= ZHive::Config->limits->drbd_reconnect->up_timeout();

	local *remove = sub {
		my $name = shift;

		delete($connect_tries{$name});
		if ($drbds{outdated}->{$name}) {
			delete($drbds{outdated}->{$name});
		}
		if ($drbds{other}->{$name}) {
			delete($drbds{other}->{$name});
		}
	};

	my $z = ZHive->new();

	my @pool_filter;
	@pool_filter = (pool => $opts->{pool}) if $opts->{pool};

	$drbds{outdated} = {
		map { $_->{name} => $_ } ZHive::Device::Disk::DRBD->list(
			{ quiet => 1 },
			name	=> \@args,
			cstate	=> ['^/connect/'],
			disk	=> ['Outdated'],
			@pool_filter
		)
	};
	$drbds{other} = {
		map { $_->{name} => $_ } ZHive::Device::Disk::DRBD->list(
			{ quiet => 1 },
			name	=> \@args,
			cstate	=> ['^/connect/'],
			disk	=> ['^Outdated'],
			@pool_filter
		)
	};

	# Filter by peer role by querying the peer node directly. The peer role
	# is always Unknown in sh_status when DRBDs are disconnected, so we
	# must ask the remote.
	#
	# TODO: This assumes each DRBD has exactly one remote peer (two-node
	# cluster). If multi-peer DRBDs are ever used, get_remote_hosts() will
	# throw in scalar context and the batching below would need to iterate
	# over each peer host and define a match policy (e.g. any peer matches).
	if ($opts->{peer_role}) {
		my (%reqs, %status_parts);

		foreach my $drbd (values(%{ $drbds{outdated} }), values(%{ $drbds{other} })) {
			my $peer = $drbd->get_remote_hosts();
			$reqs{$peer} //= ZHive::API::Request->new(host => $peer);
			$status_parts{$drbd->{name}} = $reqs{$peer}->add($drbd)->status();
		}

		async_send_requests({ ignore_exceptions => 1 }, values(%reqs));

		foreach my $name (keys(%status_parts)) {
			my $e = ZHive::API::Request->result_ignored_exception($status_parts{$name});
			if ($e) {
				Warn("Could not get peer role for $name: $e->{message}");
				delete($drbds{outdated}->{$name});
				delete($drbds{other}->{$name});
				next;
			}

			my $peer_status = ZHive::API::Request->result($status_parts{$name});
			my $peer_role   = $peer_status ? $peer_status->{role} : 'Unknown';
			if (! grep { lc($peer_role) eq lc($_) } @{ $opts->{peer_role} }) {
				delete($drbds{outdated}->{$name});
				delete($drbds{other}->{$name});
			}
		}
	}

	# Pre-compute sizes once before the loop to avoid repeated blockdev calls.
	# Uses the ll_dev because the DRBD device itself may not yet be up.
	# DRBDs whose size cannot be determined sort last regardless of direction.
	my (%size, $sort_size);
	if ($opts->{sort_by_size}) {
		foreach my $drbd (values(%{ $drbds{outdated} }), values(%{ $drbds{other} })) {
			try { $size{ $drbd->{name} } = $drbd->get_ll_dev()->get_size(); };
			catch { undef($@); warn("Cannot get size for $drbd->{name}, will reconnect last."); };
		}

		$sort_size = sub {
			my ($a, $b) = @_;
			my $sa = $size{$a};
			my $sb = $size{$b};

			return  1 if ! defined($sa);
			return -1 if ! defined($sb);

			return $opts->{sort_by_size} eq 'desc'
				? $sb <=> $sa
				: $sa <=> $sb;
		};
	}

	# Pre-populate %connect_tries to prevent going above $opts->{parallel}
	%connect_tries = (
		map { $_->{name} => 1 } ZHive::Device::Disk::DRBD->list(
			{ quiet => 1 },
			name	=> ['@all'],
			cstate	=> ['SyncSource', 'SyncTarget']
		)
	);

	my $event;
	if (! open($event, "drbdsetup events |")) {
		throw("Failed to open DRBD events");
	}

	my $s = IO::Select->new();
	$s->add($event);

	while (1) {
		@drbds = ();
		# Sort keys by name, or by size when --sort-by-size is given:
		if ($sort_size) {
			push(@drbds, map { $drbds{outdated}{$_} } sort { $sort_size->($a, $b) } keys(%{ $drbds{outdated} }));
			push(@drbds, map { $drbds{other}{$_}    } sort { $sort_size->($a, $b) } keys(%{ $drbds{other}    }));
		}
		else {
			push(@drbds, map { $drbds{outdated}{$_} } sort(keys(%{ $drbds{outdated} })));
			push(@drbds, map { $drbds{other}{$_}    } sort(keys(%{ $drbds{other}    })));
		}
		last if (!@drbds);

		while ($s->can_read(0)) {
			my $line = <$event>;
			# Make sure the events filehandle is open, and re-open and re-add it if it is not.
			if (! defined($line)) {
				$s->remove($event);
				$event = undef;
				if (! open($event, "drbdsetup events |")) {
					throw("Failed to open DRBD events");
				}
				$s->add($event);
			}
		}

		my $drbd_status = sh_status();
		foreach my $drbd (@drbds) {
			my $name = $drbd->{name};
			my $status = $drbd_status->{$name};

			# If there is no status, the DRBD was probably deleted while this script was running.
			if (! $status) {
				remove($name);
				next;
			}

			# Wait for the ll_dev to become available and give up after $opts->{up_timeout} seconds.
			$up_start_time{$name} //= time();
			if ($status->{cstate} eq 'Unconfigured') {
				if ((time() - $up_start_time{$name}) > $opts->{up_timeout}) {
					print STDERR "Failed to up $name after $opts->{up_timeout} seconds.\n";
					remove($name);
					next;
				}

				# If the lower level device exists, up the DRBD.
				if ($drbd->ll_dev_exists()) {
					my $failed = 0;
					try {
						$drbd->up_noconnect();
					};
					catch {
						$failed = 1;
						undef($@);
						warn("Failed to up $name");
						remove($name);
					};
					next if $failed;
				}

				next;
			}

			if ($status->{disk} eq 'Diskless') {
				my $failed = 0;
				try {
					$drbd->attach();
				};
				catch {
					$failed = 1;
					undef($@);
					warn("Failed to attach $name");
					remove($name);
				};
				next if $failed;
			}

			$start_time{$name} //= time();
			if ($status->{cstate} eq 'StandAlone') {
				if (defined($connect_tries{$name}) && $connect_tries{$name} >= $opts->{max_tries}) {
					warn("Attempted to connect $name $opts->{max_tries} times without success.");
					remove($name);
				}
				elsif (scalar(keys(%connect_tries)) < $opts->{parallel}) {
					$connect_tries{$name}++;
					$drbd->connect();
					$start_time{$name} = time();
				}
				else {
					# If we hit the parallel limit, then stop iterating over the DRBDs in the foreach(@drbds) so
					# it can restart at the top of the while (1) and requery DRBDs in the order they were
					# connected, hoping to find a connected DRBD early so it can start connecting others.
					last;
				}
			}
			elsif ($status->{cstate} eq 'Connected' && "$status->{disk}/$status->{pdsk}" eq 'UpToDate/UpToDate') {
				remove($name);
			}
			elsif ($status->{cstate} eq 'WFConnection' && (time - $start_time{$name}) > $opts->{timeout}) {
				warn("$name timed out after $opts->{timeout} seconds (no peer connection)");
				remove($name);
			}
			elsif ($status->{disk} eq 'Diskless' && (time - $start_time{$name}) > $opts->{timeout}) {
				warn("$name timed out after $opts->{timeout} seconds (diskless)");
				remove($name);
			}
		}

		if (keys(%connect_tries)) {
			IO::Select::select($s, undef, undef, 0.1);
		}
	}

	$s->remove($event);
	close($event);
}

sub get_xml_hash
{
	my $xml = ZHive::Object::XML->new(xml => _drbdadm('dump-xml'));
	my $hash = $xml->get_hash(
		'config.common.section.option' => 'name=value',
		'config.common.section' => 'name=option',
		'config.resource.section.option' => 'name=value',
		'config.resource.section' => 'name=option',
		'config.resource.host' => 'name',
		'config.resource' => 'name'
	);

	return $hash;
}

sub get_drbd_hash
{
	my $drbd_name = shift;

	my $hash = get_xml_hash();

	my $ret = $hash->{config}->{resource};
	if (defined($drbd_name)) {
		if ($ret->{$drbd_name}) {
			$ret = $ret->{$drbd_name};
		}
		else {
			throw("No such DRBD '$drbd_name'");
		}
	}

	return $ret;
}

sub get_config
{
	my $self = shift;

	return get_drbd_hash($self->get_name());
}

sub get_common_hash
{
	my $hash = get_xml_hash();

	return $hash->{config}->{common};
}

sub _valid_filters
{
	my @roles = ( qw(Primary Secondary Unknown) );
	my @dstates = ( qw(UpToDate Outdated Inconsistent Diskless DUnknown Consistent) );
	my @cstates = ( qw(Connected StandAlone WFConnection SyncSource SyncTarget PausedSyncS PausedSyncT VerifyS VerifyT Unconfigured) );

	return {
		role => { map { $_ => 1 } @roles },
		peer => { map { $_ => 1 } @roles },
		disk => { map { $_ => 1 } @dstates },
		pdsk => { map { $_ => 1 } @dstates },
		cstate => { map { $_ => 1 } @cstates },
	};
}

sub cstate
{
	my $self = shift;

	my $cstate = popen('drbdsetup', 'cstate', $self->get_minor());
	chomp($cstate);

	return $cstate;
}

# Returns state as "disk/pdsk", for example "UpToDate/UpToDate"
sub dstate
{
	my $self = shift;

	my $dstate = popen('drbdsetup', 'dstate', $self->get_minor());
	chomp($dstate);

	return $dstate;
}

sub is_connected
{
	my $self = shift;

	my $cstate = $self->cstate();
	if (defined($cstate) &&
			($cstate eq 'Connected' ||
			$cstate eq 'SyncSource' || $cstate eq 'SyncTarget' ||
			$cstate eq 'PausedSyncS' || $cstate eq 'PausedSyncT' ||
			$cstate eq 'VerifyS' || $cstate eq 'VerifyT')) {
		return 1;
	}

	return 0;
}

sub is_uptodate
{
	my $self = shift;

	if ($self->cstate() eq 'Connected' && $self->dstate() eq 'UpToDate/UpToDate') {
		return 1;
	}

	return 0;
}

sub up_noconnect
{
	my $self = shift;

	foreach my $action (qw/new-resource new-minor attach/) {
		_drbdadm($action, $self->{name});
	}

	return 1;
}

sub up
{
	my $self = shift;

	_drbdadm('up', $self->{name});
	return 1;
}

sub down
{
	my $self = shift;

	# There is a race where a disk is freshly UpToDate on one side but its
	# UpToDate state has not propagate to the other. In this case, down (which
	# was called by delete) will throw and fail. This is an unusual use case. It
	# is unlikely that someone will delete immediately after a completed resync,
	# but we are unable to handle that case here without knowledge of both sides.
	# In the event of the errors noted below, this function will throw:
	#
	#   Requested state change failed by peer: Concurrent state changes detected and aborted (-19)
	#   State change failed: (-10) State change was refused by peer node
	_drbdadm('down', $self->{name});
	system(qw!udevadm settle --timeout=10!);

	return 1;
}

sub connect
{
	my ($self, %opts) = @_;

	my $valid_opts = {
		'ping-timeout'		=> 1,
		'ping-int'			=> 1
	};

	my $valid_flags = {
		'discard-my-data'	=> 1
	};

	my @opts;
	push @opts, map { "--$_=$opts{$_}" } grep { defined($valid_opts->{$_}) } keys %opts;
	push @opts, map { "--$_" } grep { defined($valid_flags->{$_}) } keys %opts;

	_drbdadm('connect', $self->{name}, @opts);
	return 1;
}

sub disconnect
{
	my $self = shift;

	if ($self->cstate() ne 'StandAlone') {
		_drbdadm('disconnect', $self->{name});
	}

	return 1;
}

sub primary
{
	my ($self, $force) = @_;

	my $h = $self->status();
	if ($h->{cstate} eq 'Unconfigured') {
		$self->up();
	}

	_drbdadm('primary', $force ? '--force' : (), $self->{name});
	return 1;
}

sub secondary
{
	my $self = shift;

	system(qw!udevadm settle --timeout=10!);
	_drbdadm('secondary', $self->{name});
	return 1;
}

sub attach
{
	my $self = shift;

	_drbdadm('attach', $self->{name});
	return 1;
}

sub detach
{
	my $self = shift;

	_drbdadm('detach', $self->{name});
	return 1;
}

sub adjust
{
	my $self = shift;

	_drbdadm('adjust', $self->{name});
	return 1;
}

sub new_current_uuid
{
	my $self = shift;

	_drbdadm('--clear-bitmap', 'new-current-uuid', $self->{name});
	return 1;
}

sub is_active
{
	my $self = shift;

	my $h = $self->status();
	if ($h->{role} eq 'Primary') {
		return 1;
	}

	return 0;
}

sub ll_dev_is_active
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();

	return $ll_dev->is_active();
}

sub ll_dev_exists
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();

	return 1 if (-b $ll_dev->get_path());
	return 0;
}

sub waitfor
{
	my ($self, %opts) = @_;

	my $timeout = $opts{timeout};
	$timeout //= 0;
	delete($opts{timeout});

	my $status = $self->status();
	_sh_status_validate(\%opts, $status);

	my $done = 1;
	foreach my $arg (keys %opts) {
		$done = 0 if lc($status->{$arg}) ne lc($opts{$arg});
	}

	return $status if $done;

	open(my $event, '-|', qw/drbdsetup events/, $self->{name})
		or $self->throw($!);
	my $s = IO::Select->new();
	$s->add($event);

	my $start_time = time();

	my $prev_status;
	my %handlers;
	do {
		while ($s->can_read(0)) {
			my $line = <$event>;
			$self->throw("Unexpected close of events file descriptor") if ! defined $line;

			# If a handler is running, wait for it to finish before we exit the loop.
			if ($line =~ m/ UH \S+ ([\w-]+)/) {
				$handlers{$1}++;
			}
			elsif ($line =~ m/ UH-post \S+ ([\w-]+)/) {
				delete($handlers{$1});
			}
		}

		IO::Select::select($s, undef, undef, 1);

		$status = $self->status();

		#my %status_diff;
		#foreach my $key (keys %$status) {
		#	$status_diff{$key} = $status->{$key} if (defined($prev_status->{$key}) && $status->{$key} ne $prev_status->{$key});
		#}
		#print STDERR Dumper \%status_diff if (keys %status_diff);

		$done = 1;
		foreach my $arg (keys %opts) {
			$done = 0 if lc($status->{$arg}) ne lc($opts{$arg});
		}

		# If a handler is running, wait for it to finish before we exit the loop.
		$done = 0 if (keys %handlers);

		$prev_status = $status;
	} while (!$done && ($timeout == 0 || (time() - $start_time) < $timeout));

	#use Data::Dumper; print STDERR Dumper $status;

	close($event);

	return $status;
}

sub disk_options
{
	my ($self, %opts) = @_;

	my $valid_opts = {
		'on-io-error'               => 1,
		'fencing'                   => 1,
		'disk-barrier'              => 1,
		'disk-flushes'              => 1,
		'disk-drain'                => 1,
		'md-flushes'                => 1,
		'resync-rate'               => 1,
		'resync-after'              => 1,
		'al-extents'                => 1,
		'al-updates'                => 1,
		'discard-zeroes-if-aligned' => 1,
		'c-plan-ahead'              => 1,
		'c-delay-target'            => 1,
		'c-fill-target'             => 1,
		'c-max-rate'                => 1,
		'c-min-rate'                => 1,
		'disk-timeout'              => 1,
		'read-balancing'            => 1,
	};

	my @opts = map { "--$_=$opts{$_}" } grep { defined($valid_opts->{$_}) } keys %opts;

	_drbdadm('disk-options', $self->{name}, @opts);
	return 1;
}

sub net_options
{
	my ($self, %opts) = @_;

	my $valid_opts = {
		'protocol'               => 1,
		'timeout'                => 1,
		'max-epoch-size'         => 1,
		'max-buffers'            => 1,
		'unplug-watermark'       => 1,
		'connect-int'            => 1,
		'ping-int'               => 1,
		'sndbuf-size'            => 1,
		'rcvbuf-size'            => 1,
		'ko-count'               => 1,
		'allow-two-primaries'    => 1,
		'cram-hmac-alg'          => 1,
		'shared-secret'          => 1,
		'after-sb-0pri'          => 1,
		'after-sb-1pri'          => 1,
		'after-sb-2pri'          => 1,
		'always-asbp'            => 1,
		'rr-conflict'            => 1,
		'ping-timeout'           => 1,
		'data-integrity-alg'     => 1,
		'tcp-cork'               => 1,
		'on-congestion'          => 1,
		'congestion-fill'        => 1,
		'congestion-extents'     => 1,
		'csums-alg'              => 1,
		'csums-after-crash-only' => 1,
		'verify-alg'             => 1,
		'use-rle'                => 1,
		'socket-check-timeout'   => 1,
	};

	my @opts = map { "--$_=$opts{$_}" } grep { defined($valid_opts->{$_}) } keys %opts;

	_drbdadm('net-options', $self->{name}, @opts);
	return 1;
}

sub get_remote_hosts
{
	my $self = shift;

	my @remotes = grep { $_ ne hostname() } $self->get_hosts();

	if (wantarray) {
		return @remotes;
	}
	elsif (@remotes > 1) {
		$self->throw("More than one host, but cannot return an array to caller because !wantarray");
	}

	return $remotes[0];
}

sub get_port
{
	my ($self, $hostname) = @_;

	my $hash = get_drbd_hash($self->get_name());

	$hostname //= hostname();

	return $hash->{host}->{$hostname}->{address}->{port};
}

sub get_secret
{
	my $self = shift;

	my $hash = get_drbd_hash($self->get_name());

	return $hash->{section}->{net}->{'shared-secret'};
}

# Needed for APIs to fetch DRBD objects remotely.
# Returns undef if not found.
sub get_drbd_by_name
{
	my ($class, $name) = @_;

	# get_drbd_by_name is used to test the existence of DRBDS, so we
	# do not use _drbdadm() since it throws.
	my $minor = _drbdadm('sh-minor', $name);

	if (($? >> 8) != 0) {
		return undef;
	}

	chomp($minor);

	return $class->new(name => $name, minor => $minor);
}

sub get_next_minor
{
	my ($class, $hostname) = @_;

	my $hash = get_drbd_hash();

	my $next_minor = ZHive::Config->drbd->first_minor() - 1;
	foreach my $drbd_name (keys %{ $hash }) {
		my $minor = $hash->{$drbd_name}->{host}->{$hostname}->{volume}->{device}->{minor};
		$minor //= -1;

		$next_minor = $minor > $next_minor ? $minor : $next_minor;
	}

	return $next_minor + 1;
}

sub get_next_port
{
	my ($class, $hostname) = @_;

	my $hash = get_drbd_hash();

	my $next_port = ZHive::Config->drbd->first_port() - 1;
	foreach my $drbd_name (keys %{ $hash }) {
		my $port = $hash->{$drbd_name}->{host}->{$hostname}->{address}->{port};
		$port //= -1;

		$next_port = $port > $next_port ? $port : $next_port;
	}

	return $next_port + 1;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub get_ko_count
{
	my $self = shift;

	my $hash = get_xml_hash();

	my $ko_count = $hash->{config}->{resource}->{$self->get_name()}->{section}->{net}->{ko_count};
	$ko_count //= $hash->{config}->{common}->{section}->{net}->{'ko-count'};

	# if all else fails, see drbd/linux/drbd_limits.h:#define drbd_ko_count_def  7
	$ko_count //= 7;

	return $ko_count;
}

sub get_minor
{
	my $self = shift;

	my $hash = get_drbd_hash($self->get_name());

	return $hash->{host}->{hostname()}->{volume}->{device}->{minor};
}

sub get_hosts
{
	my $self = shift;

	my $hash = get_drbd_hash($self->get_name());

	# The function _write_res will use the hostname _missinghost if only
	# one host is specified. The underscore makes this intentionally an
	# invalid hostname, so exclude it when returning the list of hosts.
	return grep { $_ ne '_missinghost' } keys(%{ $hash->{host} });
}

sub get_ll_dev
{
	my $self = shift;

	if (! defined($self->{ll_dev})) {
		$self->{ll_dev} = _drbdadm('sh-ll-dev', $self->{name});
		chomp($self->{ll_dev});
	}

	return ZHive::Device::Disk->detect(path => $self->{ll_dev});
}

sub snapshot
{
	my ($self, %opts) = @_;

	my $snapshot_name;
	if (defined($opts{name})) {
		# The "name" that is passed as an option to $self->ll_dev_snapshot() is passed to
		# $ll_dev->snapshot() directly.
		$snapshot_name = $opts{name};
	}
	else {
		# If no name is defined, create a resource with a date.
		$opts{date} //= ZHive::Date->new();
		$snapshot_name = ZHive::Device::Disk::_snapshot_name(%opts, name => $self->get_name());
	}

	my $snapshot_file = _snapshot_path() . "/$snapshot_name.json";

	# Disconnect during snapshot for a cleaner clone resync.
	$opts{disconnect} //= 1 if $opts{clone};

	my $host_devices = $self->ll_dev_snapshot(%opts);

	my $ret;
	if ($opts{clone}) {
		my $clone = __PACKAGE__->add_res(name => $snapshot_name, hosts => $host_devices);
		foreach my $hv (keys(%$host_devices)) {
			if ($hv eq hostname()) {
				$clone->up();
			}
			else {
				my $req = ZHive::API::Request->new(host => $hv);
				my $clone_remote = $req->add($clone);
				$clone_remote->up();
				async_send_requests($req);
			}
		}

		$ret = $clone;
	}
	else {
		my %hash = (
			config => $self->get_config(),
			ll_devs => $host_devices
		);

		zhive_write($snapshot_file, JSON::to_json(\%hash, { pretty => 1, convert_blessed => 1 }));

		$ret = ZHive::Device::Disk::DRBD::Snapshot->new(name => $snapshot_name);
	}

	return $ret;
}

sub activate
{
	my $self = shift;

	return $self->primary();
}

sub deactivate
{
	my $self = shift;

	return $self->secondary();
}

sub pre_attach
{
	my ($self, $vm) = @_;

	if ($vm->is_active()) {
		my $role = _drbdadm('role', $self->{name});

		if ($role =~ m!^Primary!) {
			try { $self->secondary(); };
			catch {
				my $vm_name = $vm->get_name();
				$self->throw("Refusing to attach disk to $vm_name because DRBD is being held open.");
			};
		}
		elsif ($role =~ m!Primary$!) {
			my $vm_name = $vm->get_name();
			$self->throw("Refusing to attach disk to $vm_name because it is primary on peer.");
		}

		my $ll_dev = $self->get_ll_dev();
		$ll_dev->pre_attach($vm);
		$self->primary();
	}

	return $self->SUPER::pre_attach($vm);
}

sub post_detach
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();

	return $self->secondary() && $ll_dev->post_detach();
}

sub ll_dev_snapshot
{
	my ($self, %opts) = @_;

	$opts{date} //= ZHive::Date->new();

	my $snap_local = $opts{snap_local};
	my $snap_remote = $opts{snap_remote};
	my $disconnect = $opts{disconnect};
	my $no_reconnect = $opts{no_reconnect};

	delete($opts{snap_local});
	delete($opts{snap_remote});
	delete($opts{disconnect});
	delete($opts{no_reconnect});

	$self->disconnect() if $disconnect;

	my $localhost = hostname();

	my %ll_devs;
	my %reqs;
	foreach my $host ($self->get_hosts()) {
		next if $snap_local && $host ne $localhost;
		next if $snap_remote && $host eq $localhost;
		next if ! ZHive::Corosync::node_online($host);

		$reqs{$host} //= ZHive::API::Request->new(host => $host);

		my $ll_dev_api = $reqs{$host}->add($self)->get_ll_dev();
		$ll_devs{$host} = $ll_dev_api->snapshot(%opts);
	}

	async_send_requests({ ignore_exceptions => 1 }, values(%reqs));

	$self->connect() if $disconnect && ! $no_reconnect;

	my %exceptions;
	foreach my $host (keys %ll_devs) {
		my $e = ZHive::API::Request->result_ignored_exception($ll_devs{$host});
		if ($e) {
			push(@{ $exceptions{$host} }, $e);
		}
		else {
			$ll_devs{$host} = ZHive::API::Request->result($ll_devs{$host});
		}
	}

	if (%exceptions) {
		if (! $exceptions{$localhost}) {
			$self->throw("Failed to snapshot $self->{name} on remote host. Make sure it's a member of Pacemaker or use the option 'local'.", exception_list => [ map { @$_ } values(%exceptions) ]);
		}
		else {
			$self->throw("Failed to snapshot $self->{name} on one or more hosts.",
				exception_list => [ map { @$_ } values(%exceptions) ]);
		}
	}

	return \%ll_devs;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _get_drbds
{
	my $class = shift;

	my $drbd_dir;
	my $is_snapshot = 0;
	if ($class eq __PACKAGE__) {
		$drbd_dir = '/etc/drbd.d';
	}
	else {
		$is_snapshot = 1;
		$drbd_dir = ZHive::Config->paths->snapshots() . '/drbd';
	}

	opendir(my $dh, $drbd_dir);
	my @confs = sort grep { !/^\.+$/ } readdir($dh);
	close($dh);

	my @drbds;
	foreach my $conf (@confs) {
		my $name = $conf;
		if ($is_snapshot) {
			$name =~ s!\.json$!!;
		}
		else {
			next if $name !~ m!\.res$!;
			$name =~ s!\.res$!!;
		}

		push(@drbds, $class->new(name => $name));
	}

	return @drbds;
}

sub _drbdadm
{
	my @args = @_;

	if (! -x '/usr/sbin/drbdadm') {
		throw("You must have drbd-utils installed to use DRBDs");
	}

	my ($stdout, $stderr);
	popen3([ 'drbdadm', @args ], undef, \$stdout, \$stderr);

	$stdout //= '';
	$stderr //= '';

	if (($? >> 8) != 0) {
		if ($stderr =~ /modinfo/) {
			$stderr =~ s/\s*$//s;
			$stderr .= "\nIs the DRBD kernel module (drbd.ko) loaded?";
		}
		throw("'drbdadm " . join(' ', @args) . "' failed: $stderr $stdout");
	}

	return $stdout;
}

# Must be called classfully even if there is no object (i.e. ZHive::Device::Disk::DRBD->_write_res();)
sub _write_res
{
	my ($class, %opts) = @_;

	my ($res_file, $template);

	if (!defined($opts{name})) {
		throw("Resource name is required to add a resource.");
	}

	if ($opts{name} !~ m/^[a-zA-Z0-9\._-]+$/) {
		throw("Resource name contains illegal characters.");
	}

	$res_file = "/etc/drbd.d/$opts{name}.res";

	if (!$opts{overwrite} && -e $res_file) {
		throw("Resource file $res_file already exists.");
	}

	my $num = 0;
	foreach my $host (keys %{ $opts{hosts} }) {
		next unless defined $opts{hosts}->{$host};

		$num++;
		$opts{"host$num"} = $host;
		$opts{"host${num}_port"} = $opts{hosts}->{$host}->{port};
		$opts{"host${num}_minor"} = $opts{hosts}->{$host}->{minor};
		$opts{"host${num}_address"} = $opts{hosts}->{$host}->{address};
		$opts{"host${num}_ll_dev"} = $opts{hosts}->{$host}->{ll_dev};
	}

	# If only one host is specified, create a fake one so that DRBD is happy.
	if ($num == 1) {
		my ($host) = values(%{ $opts{hosts} });
		$num++;
		$opts{"host$num"} = "_missinghost";
		$opts{"host${num}_port"} = $host->{port};
		$opts{"host${num}_minor"} = $host->{minor};
		$opts{"host${num}_address"} = "127.0.1.1";
		$opts{"host${num}_ll_dev"} = "missing";
	}

	delete $opts{hosts};

	$template = ZHive::Template::parse_template('drbd', undef, %opts);

	open(my $fh, '>', $res_file)
		or throw("Couldn't write resource file for $opts{name}.");

	print $fh $template;

	close($fh);
}

sub _delete_res
{
	my $self = shift;

	return unlink('/etc/drbd.d/' . $self->{name} . '.res');
}

sub _sh_status_validate
{
	my ($opt, $sh_status) = @_;

	return 0 unless defined($sh_status);

	foreach my $key (keys %{ $opt }) {
		if (defined($opt->{$key}) && !defined($sh_status->{$key})) {
			throw("$key is not defined as provided by drbdsetup sh-status");
		}
	}
}

sub _snapshot_path
{
	my $path = ZHive::Config->paths->snapshots() . 'drbd/';

	if (! -d $path) {
		zhive_mkdir($path);
	}

	return $path;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DRBD - Manage DRBD volumes


=head1 SYNOPSIS

    use ZHive::Device::Disk::DRBD;

    $drbd = ZHive::Device::Disk::DRBD->new(name => $name);
    $drbd->up();


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item my $drbd = ZHive::Device::Disk::DRBD->add_from_snapshot(I<$opts>, I<$new_name>);

Create a L<ZHive::Device::Disk::DRBD> object from a snapshot, assuming
the DRBD does not already exist.

I<$new_name> is the name to give the new DRBD.

Required keys in I<$opts>:

=over 4

=item B<config> I<hashref>

DRBD configuration hashref, as returned by C<get_config()>

=item B<snap_date> I<date>

L<ZHive::Date> object of the snapshot's date

=item B<snap_tag> I<tag>

Tag of the snapshot

=back


=item my $drbd = ZHive::Device::Disk::DRBD->add_res(I<%opts>);

Create a resource file for a new DRBD.

Options:

=over 4

=item B<name> I<name>

Name of the DRBD

=item B<hosts> I<hashref>

Hash of hosts to be configured. Requires one host, optionally taking a
second. Format if B<hosts> is { I<$host1> => I<$ll_dev1>, I<$host2> =>
I<$ll_dev2> }

=item B<overwrite> I<1>|I<0>

Overwrite the DRBD volume of the given B<name> if it already
exists. Defaults to 0.

=back


=item ZHive::Device::Disk::DRBD->reconnect([I<$opts>], I<@args>);

Reconnect DRBD volumes. I<@args> is an array passed to
ZHive::Device::Disk::DRBD->list() as a list of the names of
DRBDs. As such, it takes the same format as the B<name> filter in
ZHive::Device::Disk::DRBD->list()

Options:

=over 4

=item B<parallel> I<num>

How many DRBDs to connect at the same time. Defaults to
ZHive::Config->limits->drbd_reconnect->parallel()

=item B<max_tries> I<num>

The number of times to attempt to reconnect a DRBD
volume before giving up and skipping it. Defaults to
ZHive::Config->limits->drbd_reconnect->max_tries()

=item B<timeout> I<num>

How long to wait before retrying a connection. Defaults to
ZHive::Config->limits->drbd_reconnect->timeout()

=item B<up_timeout> I<num>

How long to wait before trying an up command. Defaults to
ZHive::Config->limits->drbd_reconnect->up_timeout()

=item B<pool> I<arrayref>

Filter DRBDs by pool. Accepts the same format as the B<name> filter
(names, /regex/, @groups, ^negation). Resolved to lower level device
paths via pool membership.

=item B<sort_by_size> I<asc>|I<desc>

Sort DRBDs by size before reconnecting. I<asc> reconnects smallest first;
I<desc> reconnects largest first. DRBDs whose size cannot be determined
are placed last regardless of direction. Sorting is stable within the
Outdated-first, other-second priority groups.

=item B<peer_role> I<arrayref>

Filter DRBDs by the role reported by the peer node. The peer is queried
directly because disconnected DRBDs always report Unknown for peer role
locally.

=back


=item $drbd->delete(%opts);

Delete a DRBD. Allowed arguments are:

=over 4

=item B<local> I<1>|I<0>

Delete locally only. Defaults to 0

=item B<tag> I<tag>

Tag of the renamed lower level device after $drbd is deleted. Defaults
to C<deleted>.

=back


=item $drbd->init();

Initialize the DRBD by creating the metadata.


=item $drbd->resize(I<$size>);

Resize $drbd's lower level devices and then itself. If I<$size> is not
specified, will only send a resize request to $drbd and not its lower
level devices.


=item my @drbds = ZHive::Device::Disk::DRBD->list(I<%filters>);

Returns an list of L<ZHive::Device::Disk::DRBD> objects

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> => [ 'I<name1>'[, 'I<name2>', ...] ]

Filters DRBDs based on the array of names. Supports groups

=item B<ll_dev> => [ I<$ll_dev1>[, I<$ll_dev2>, ...] ]

Filters DRBDs based on the array of lower level devices

=item B<pool> => [ I<$pool1>[, I<$pool2>, ...] ]

Filters DRBDs by pool membership. Resolves pool names to their member
volume paths and matches against lower level devices. Supports names,
/regex/, @groups, and ^negation.

=item B<role> => [ I<$role1>[, I<$role2>, ...] ]

Filters DRBDs based on the array of roles.

Supported roles:

=over 4

=item Primary

=item Secondary

=item Unknown

=back

=item B<peer> => [ I<$role1>[, I<$role2>, ...] ]

Filters DRBDs based on peer role given the array of roles. Same supported
roles as above.

=item B<disk> => [ I<$status1>[, I<$status2>, ...] ]

Filters DRBDs based on the disk status given the array of statuses.

Supported statuses:

=over 4

=item UpToDate

=item Outdated

=item Inconsistent

=item Diskless

=item DUnknown

=item Consistent

=back

=item B<pdsk>

Filters DRBDs based on the peer disk status given the array of
statuses. Same supported statuses as above.

=item B<cstate>

Filters DRBDs based on the connection state given the array of states.

Supported states:

=over 4

=item Connected

=item StandAlone

=item WFConnection

=item SyncSource

=item SyncTarget

=item PausedSyncS

=item PausedSyncT

=item VerifyS

=item VerifyT

=item Unconfigured

=back

=back


=item my $status = $drbd->status();

Returns the status of $drbd as a I<HASHREF>. Fields include flags_susp,
pdsk, disk, volume, res_name, minor, flags_aftr_isp, resynced_percent,
flags_peer_isp, sh_status_process, cstate, peer, known, role, secret,
port, ll_dev, and flags_user_isp


=item my $cstate = $drbd->cstate();

Returns the connection state of $drbd


=item my $dstate = $drbd->dstate();

Returns the disk state of $drbd


=item my $conn_status = $drbd->is_connected();

Returns 1 if connected, otherwise returns 0. The following states are
considered connected: Connected, SyncSource, SyncTarget, PausedSyncS,
PausedSyncT, VerifyS, VerifyT


=item my $uptodate_status = $drbd->is_uptodate();

Returns 1 if connected and UpToDate/UpToDate, otherwise returns 0


=item $drbd->up();

Up and connect $drbd


=item $drbd->up_noconnect();

Same as $drbd->up, but will not connect the volume


=item $drbd->down();

Down $drbd


=item $drbd->connect(I<%opts>);

Connect $drbd

Options:

=over 4

=item B<ping-timeout> I<num>

Define the timeout for replies to keep-alive packets. See L<drbdsetup>
for more details.

=item B<ping-int> I<num>

When the TCP/IP connection to a peer is idle for more than ping-int
seconds, DRBD will send a keep-alive packet to make sure that a failed
peer or network connection is detected reasonably soon. See L<drbdsetup>
for more details.

=item B<discard-my-data> I<1>

Discard the local data and resynchronize with the peer that has the most
up-to-data data. Use this option to manually recover from a split-brain
situation.

=back


=item $drbd->disconnect();

Disconnect $drbd


=item $drbd->primary();

Set $drbd to primary


=item $drbd->activate();

Same as $drbd->primary()


=item $drbd->secondary();

Set $drbd secondary


=item $drbd->deactivate();

Same as $drbd->secondary()


=item $drbd->attach();

Attach the lower level device of $drbd


=item $drbd->detach();

Detach the lower level device of $drbd


=item $drbd->adjust();

Adjust $drbd, re-reading and applying configuration. Adjust also
connects $drbd


=item $drbd->new_current_uuid();

Clear the bitmap and generate a new current UUID. See L<drbdsetup> for details.


=item $state = $drbd->is_active();

Returns 1 if $drbd is primary on the host where the check is run from,
otherwise returns 0.


=item $state = $drbd->ll_dev_is_active();

Returns 1 if the lower level device is active, otherwise returns 0.


=item $state = $drbd->ll_dev_exists();

Returns 1 if the lower level device exists, otherwise returns 0.


=item $drbd->pre_attach(I<$vm>);

Prepares $drbd to be attached to I<$vm>. if I<$vm> is running,
pre_attach() will be called on the lower level devices of $drbd and it
will be primaried. It also up-calls pre_attach() on L<ZHive::Disk>
to receive a drive letter.


=item $drbd->post_detach();

Runs $drbd->secondary() and then calls post_detach on its lower level
device.


=item $ll_dev_hashref = $drbd->ll_dev_snapshot(%opts);

Snapshot the ll_devs of $drbd. Returns a hash of lower level devices as {
I<hostname> => $ll_dev, ... }.

Allowed arguments are:

=over 4

=item snap_local => 1

Snapshot locally only

=item snap_remote => 1

Snapshot remotely only

=item disconnect => 1

Disconnect $drbd before snapshotting and reconnect after. Useful for
producing cleaner clone resyncs.

=item no_reconnect => 1

When used with C<disconnect>, suppress the reconnect after snapshotting.

=item date => I<date>

Override the date with a L<ZHive::Date> object.

=item tag => I<tag>

The tag of the snapshot. Defaults to C<manual>

=item name => I<name>

The name to give the snapshot. This option is mutually exclusive with
date and name.

=back

All non-drbd options are passed to $ll_dev->snapshot. For example,
see L<ZHive::Device::Disk::LVM::LV::Thin>


=item my $snapshot = $drbd->snapshot(%opts);

Snapshot $drbd, and optionally return a new DRBD object.

Available options:

=over 4

=item clone => 1

Return a cloned DRBD object. If this option is not passed or set to 0,
only snapshot the lower level devices and return true on success.

=back

See ll_dev_snapshot for additional options.


=item my $ll_dev = $drbd->get_ll_dev();

Get the lower level device of $drbd


=item my @hosts = $drbd->get_hosts();

Return the hostnames of hosts configured for $drbd


=item my $remote_host = $drbd->get_remote_hosts();

Returns an array of remote hosts if wantarray, otherwise returns the
single remote host. Throws if called in scalar context and more than one
remote host is configured.


=item my $port = $drbd->get_port();

Return the port of $drbd


=item my $ko_count = $drbd->get_ko_count();

Return the ko_count of $drbd


=item my $minor = $drbd->get_minor();

Return the minor of $drbd


=item my $secret = $drbd->get_secret();

Return the secret of $drbd


=item my $drbd = ZHive::Device::Disk::DRBD->get_drbd_by_name($name);

Returns a DRBD of the name $name. Returns undef if not found.


=item $drbd->waitfor(I<%opts>);

Wait for $drbd's statuses to change to the values provided.

Options:

=over 4

=item B<timeout> I<num>

How long to wait, in seconds. A value of 0 waits indefinitely.

=item B<disk> I<state>

Valid states: UpToDate, Outdated, Inconsistent, Diskless, DUnknown
and Consistent

=item B<pdsk> I<state>

Valid states are the same as for disk

=item B<cstate> I<state>

Valid states: Connected, StandAlone, WFConnection, SyncSource,
SyncTarget, PausedSyncS, PausedSyncT, VerifyS, VerifyT, and Unconfigured

=item B<role> I<role>

Valid roles: Primary, Secondary, and Unknown

=item B<peer> I<role>

Valid roles are the same as for role

=back


=item $drbd->disk_options(I<%opts>);

Change the disk options of $drbd. Format is I<option> => I<value>. See L<drbd.conf(5)>.


=item $drbd->net_options(I<%opts>);

Change the net options of $drbd. Format is I<option> => I<value>. See L<drbd.conf(5)>.


=item my $status = ZHive::Device::Disk::DRBD::sh_status(I<$drbdname>);

Same as $drbd->status(), but takes a DRBD name rather than being called
on an object.


=item my $hashref = ZHive::Device::Disk::DRBD::get_xml_hash();

Returns a hashref of the result of `drbdadm dump-xml`


=item my $hashref = ZHive::Device::Disk::DRBD::get_drbd_hash(I<$name>);

Returns the hashref of the DRBD I<$name> as provided by
ZHive::Device::Disk::DRBD::get_xml_hash()


=item my $config = $drbd->get_config();

Returns get_drbd_hash($drbd->get_name());


=item my $hashref = ZHive::Device::Disk::DRBD::get_common_hash();

Returns the common section as provided by
ZHive::Device::Disk::DRBD::get_xml_hash()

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
