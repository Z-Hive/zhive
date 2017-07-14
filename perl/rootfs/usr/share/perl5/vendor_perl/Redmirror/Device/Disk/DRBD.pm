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

package Redmirror::Device::Disk::DRBD;
use parent 'Redmirror::Device::Disk';

use strict;
use warnings;

use Redmirror::Common qw/popen popen3 randbytes_base64/;
use Redmirror::Exception;
use Redmirror::Config;
use Redmirror::API::Request;
use Redmirror::Template;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;

use Sys::Hostname;
use IO::Select;
use Socket;
use POSIX;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
		ll_dev	=> 'path_t',
		hosts	=> 'ARRAY',
	};
}

sub new
{
	my ($class, %args) = @_;

	if ( !defined($args{name}) && defined($args{path}) && -b $args{path} && defined($args{minor})) {
		$args{name} = popen('drbdadm', 'sh-resource', "minor-$args{minor}");
		chomp($args{name});
	}

	if (! defined($args{name})) {
		if ($args{path} =~ m!/dev/drbd/by-res/(.*)$!) {
			$args{name} = $1;
		}
		else {
			throw("Missing required argument name.");
		}
	}

	my $name = $args{name};

	$args{major} = 147;

	if (! defined($args{minor})) {
		$args{minor} = popen3([ 'drbdadm', 'sh-minor', $name ]);
		chomp($args{minor}) if defined($args{minor});
	}

	$class->SUPER::new(path => "/dev/drbd/by-res/$name", %args);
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
		my $req = Redmirror::API::Request->new(host => $host);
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
				# TODO: Address should be taken from Redmirror->get_drbd_local_ip or something.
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
			my $p = Redmirror::API::Request->result($hostinfo{$h}->{port}->{$host});
			my $m = Redmirror::API::Request->result($hostinfo{$h}->{minor}->{$host});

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

	foreach my $host (keys %{ $opts{hosts} }) {
		my $req = Redmirror::API::Request->new(host => $host);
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

	foreach my $host ($self->get_hosts()) {
		next if $opts{local} && $host ne $localhost;

		my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $self);

		my $ll_dev_api = $drbd_api->get_ll_dev();

		$drbd_api->down() || $self->throw("Unable to down $self->{name} on $host, see logs.");

		$ll_dev_api->rename(%opts);
		$drbd_api->_delete_res();
	}

	# Do our best to invalidate this object since it was deleted:
	delete($self->{$_}) foreach keys %$self;
	bless($self, 'DRBD_DELETED_OBJECT');

	return 1;
}

sub init
{
	my $self = shift;

	my $txt = '';
	popen3([ qw/drbdadm -- --force wipe-md/, $self->{name} ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	$txt = '';
	popen3([ qw/drbdadm -- --force --peer-max-bio-size 1M/,
			'--al-stripes', Redmirror::Config->drbd->al_stripes(),
			'--al-stripe-size-kB', Redmirror::Config->drbd->al_stripe_size_kb(),
			'create-md', $self->{name} ],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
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
			my $req = Redmirror::API::Request->new(host => $host);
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

	my $txt = '';
	popen3([ qw/drbdadm --/,
			'--al-stripes', Redmirror::Config->drbd->al_stripes(),
			'--al-stripe-size-kB', Redmirror::Config->drbd->al_stripe_size_kb(),
			'--assume-clean', 'resize', $self->{name} ],
		undef, \$txt, \$txt
	);
	my $ret = ($? >> 8);

	if ($secondary) {
		$self->secondary();
	}

	if ($ret != 0) {
		$self->throw($txt);
	}

	return 1;
}

sub ll_dev_snapshot
{
	my ($self, %opts) = @_;

	$opts{date} //= Redmirror::Device::Disk::_snapshot_date();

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
	foreach my $host ($self->get_hosts()) {
		next if $snap_local && $host ne $localhost;
		next if $snap_remote && $host eq $localhost;

		my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $self);
		my $ll_dev_api = $drbd_api->get_ll_dev();
		$ll_devs{$host} = $ll_dev_api->snapshot(%opts);
	}

	$self->connect() if $disconnect && ! $no_reconnect;

	return \%ll_devs;
}

sub snapshot
{
	my ($self, %opts) = @_;

	my $name;
	if (defined($opts{name})) {
		# By convention, lower level devices end in -drbd so we add it here during clone.
		# The "name" that is passed as an option to $self->ll_dev_snapshot() is passed to
		# $ll_dev->snapshot() directly.
		$name = $opts{name};
		$opts{name} .= '-drbd';
	}
	else {
		# If no name is defined, create a resource with a date.
		$opts{date} //= Redmirror::Device::Disk::_snapshot_date();
		$name = Redmirror::Device::Disk::_snapshot_name(%opts, name => $self->get_name());
	}

	my $host_devices = $self->ll_dev_snapshot(%opts);

	if ($opts{clone}) {
		return __PACKAGE__->add_res(name => $name, hosts => $host_devices);
	}

	return $host_devices ? 1 : 0;
}

sub status
{
	my $self = shift;

	my $status = popen('drbdsetup', 'sh-status', $self->get_minor());

	my %status;
	foreach my $x (split(/[\r\n]+/s, $status)) {
		my ($var, $val) = split(/=/, $x);
		$var =~ s/^_//;
		$status{$var} = $val;
	}

	# This is a special case where it is locally diskless and up but not connected.
	# In this case, ($status{disk} eq ''), so we set it to diskless:
	if ($status{disk} eq '' && $status{cstate} eq 'Unconfigured' && $status{known} eq 'Unconfigured') {
		$status{disk} = 'Diskless';
	}

	return \%status;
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

sub up_noconnect
{
	my $self = shift;

	my $ret = 1;
	foreach my $action (qw/new-resource new-minor attach/) {
		popen('drbdadm', $action, $self->{name});
		$ret = ($? >> 8) == 0;
		last if !$ret;
	}

	return $ret;
}

sub up
{
	my $self = shift;

	popen('drbdadm', 'up', $self->{name});
	return ($? >> 8) == 0;
}

sub down
{
	my $self = shift;

	popen('drbdadm', 'down', $self->{name});
	my $ret = ($? >> 8);
	popen('udevadm', 'settle');

	return $ret == 0;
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

	popen('drbdadm', 'connect', $self->{name}, @opts);
	return ($? >> 8) == 0;
}

sub disconnect
{
	my $self = shift;

	popen('drbdadm', 'disconnect', $self->{name});
	return ($? >> 8) == 0;
}

sub primary
{
	my ($self, $force) = @_;

	popen('drbdadm', 'primary', $force ? '--force' : (), $self->{name});
	return ($? >> 8) == 0;
}

sub secondary
{
	my $self = shift;

	popen('udevadm', 'settle');
	popen('drbdadm', 'secondary', $self->{name});
	return ($? >> 8) == 0;
}

sub attach
{
	my $self = shift;

	popen('drbdadm', 'attach', $self->{name});
	return ($? >> 8) == 0;
}

sub detach
{
	my $self = shift;

	popen('drbdadm', 'detach', $self->{name});
	return ($? >> 8) == 0;
}

sub adjust
{
	my $self = shift;

	popen('drbdadm', 'adjust', $self->{name});
	return ($? >> 8) == 0;
}

sub new_current_uuid
{
	my $self = shift;

	popen('drbdadm', '--clear-bitmap', 'new-current-uuid', $self->{name});
	return ($? >> 8) == 0;
}

sub pre_attach
{
	my ($self, $vm) = @_;

	if ($vm->is_active()) {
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

sub get_ll_dev
{
	my $self = shift;

	my $ll_dev = popen(qw/drbdadm sh-ll-dev/, $self->{name});
	chomp($ll_dev);

	$self->{ll_dev} = $ll_dev;

	return Redmirror::Device::Disk->detect(path => $ll_dev);
}

sub get_hosts
{
	my $self = shift;

	my $xml = $self->_drbd_dump_xml();

	# The function _write_res will use the hostname _missinghost if only
	# one host is specified. The underscore makes this intentionally an
	# invalid hostname, so exclude it when returning the list of hosts.
	return grep { $_ ne '_missinghost' } keys($xml->{host});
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

# hostname is optional, defaults to hostname() in _xml_get_port
sub get_port
{
	my ($self, $hostname) = @_;

	return _xml_get_port($self->_drbd_dump_xml(), $hostname);
}

sub get_minor
{
	my $self = shift;

	return _xml_get_minor($self->_drbd_dump_xml());
}

sub get_secret
{
	my $self = shift;

	return _xml_get_secret($self->_drbd_dump_xml());
}

# Needed for APIs to fetch DRBD objects remotely
# Returns undef if not found.
sub get_drbd_by_name
{
	my ($class, $name) = @_;

	my $minor = popen('drbdadm', 'sh-minor', $name);

	if (($? >> 8) != 0) {
		return undef;
	}

	chomp($minor);

	return $class->new(name => $name, minor => $minor);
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

	return if $done;

	open(my $event, '-|', qw/drbdsetup events/, $self->{name})
		or $self->throw($!);
	my $s = IO::Select->new();
	$s->add($event);

	my $start_time = time();

	do {
		while ($s->can_read(0)) {
			my $line = <$event>;
			$self->throw("Unexpected close of events file descriptor") if ! defined $line;
		}

		IO::Select::select($s, undef, undef, 1);

		$status = $self->status();

		$done = 1;
		foreach my $arg (keys %opts) {
			$done = 0 if lc($status->{$arg}) ne lc($opts{$arg});
		}
	} while (!$done && ($timeout == 0 || (time() - $start_time) < $timeout));

	close($event);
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

	popen('drbdadm', 'disk-options', $self->{name}, @opts);
	return ($? >> 8) == 0;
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

	popen('drbdadm', 'net-options', $self->{name}, @opts);
	return ($? >> 8) == 0;
}

sub sh_status
{
	open(my $drbd_status, "drbdadm sh-status |")
		or throw("Could not run drbdadm sh-status: $!");

	my $res;
	my $drbds;
	while (defined(my $line = <$drbd_status>)) {
		chomp($line);
		next unless length($line);

		my ($var, $val) = split(/=/, $line);
		$var =~ s/^_//;

		if ($var eq 'conf_res_name') {
			$res = $val;
			next;
		}

		if (defined($res)) {
			$drbds->{$res}->{$var} = $val;
		}
	}

	close($drbd_status);

	return $drbds;
}

sub dump_xml_all
{
	require XML::LibXML::Simple;

	open(my $in, 'drbdadm dump-xml|')
		or throw("Cannot dump DRBD xml: $!");

	my $xml;
	{ local $/; $xml = <$in>; }
	close($in);

	my $resources = XML::LibXML::Simple::XMLin($xml,
						ForceArray => 'section',
							KeyAttr => {
								section => 'name',
								option => 'name',
								host => 'name',
								volume => 'disk',
								resource => 'name'
							},
							ContentKey => '-value'
						);

	return $resources->{resource};
}

sub get_next_minor
{
	my ($class, $hostname) = @_;

	my $xml = dump_xml_all();

	my $next_minor = 7700 - 1;
	foreach my $drbd_name (keys %{ $xml }) {
		my $minor = _xml_get_minor($xml->{$drbd_name}, $hostname);

		$next_minor = $minor > $next_minor ? $minor : $next_minor;
	}

	return $next_minor + 1;
}

sub get_next_port
{
	my ($class, $hostname) = @_;

	my $xml = dump_xml_all();

	my $next_port = 7700 - 1;
	foreach my $drbd_name (keys %{ $xml }) {
		my $port = _xml_get_port($xml->{$drbd_name}, $hostname);

		$next_port = $port > $next_port ? $port : $next_port;
	}

	return $next_port + 1;
}

# Must be called classfully even if there is no object (i.e. Redmirror::Device::Disk::DRBD->_write_res();)
sub _write_res
{
	my ($class, %opts) = @_;

	my ($res_file, $template);

	if (!defined($opts{name})) {
		throw("Resource name is required to add a resource.");
	}

	if ($opts{name} !~ m/^[a-zA-Z0-9_-]+$/) {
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

	$template = Redmirror::Template::parse_template('drbd', undef, %opts);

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

sub _drbd_dump_xml
{
	require XML::LibXML::Simple;

	my $self = shift;

	my $err;
	my $xml_raw = popen3([ qw/drbdadm dump-xml/, $self->{name} ],
		undef, undef, \$err);

	if (($? >> 8) != 0) {
		$self->throw("Could not run drbdadm dump-xml $self->{name}: $!: $err");
	}

	my $xml = XML::LibXML::Simple::XMLin($xml_raw,
		ForceArray => 'section',
		KeyAttr => {
			section => 'name',
			option => 'name',
			host => 'name',
			volume => 'disk',
			resource => 'name'
		},
		ContentKey => '-value'
	);

	return $xml;
}

# The _xml_get_* functions expect XML as presented by $self->_drbd_dump_xml(),
# or dump_xml_all()->{resname}

sub _xml_get_secret
{
	my $xml = shift;

	return $xml->{section}->{net}->{option}->{'shared-secret'};
}

sub _xml_get_ll_dev
{
	my ($xml, $hostname) = @_;

	$hostname //= hostname();

	return [ keys(%{ $xml->{host}->{$hostname}->{volume} }) ]->[0];
}

sub _xml_get_minor
{
	my ($xml, $hostname) = @_;

	$hostname //= hostname();

	my $ll_dev = _xml_get_ll_dev($xml);

	return $xml->{host}->{$hostname}->{volume}->{$ll_dev}->{device}->[0]->{minor};
}

sub _xml_get_port
{
	my ($xml, $hostname) = @_;

	$hostname //= hostname();

	return $xml->{host}->{$hostname}->{address}->[0]->{port};
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DRBD - Manage DRBD volumes


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DRBD;

    $drbd = Redmirror::Device::Disk::DRBD->new(name => $name);

    $drbd->up();


=head2 Parent

L<Redmirror::Device::Disk>


=head2 Methods

=over 4

=item my $drbd = Redmirror::Device::Disk::DRBD->add_res(%opts);

Create a resource file for a new DRBD. Allowed arguments are:

=over 4

=item name => I<name>

Name of the DRBD

=item hosts => { I<host1> => I<ll_dev>, I<host2> => I<ll_dev> }

Hash of hosts to be configured. Requires one host, optionally taking a
second in the format $hostname => $ll_dev

=back


=item $drbd->delete(%opts);

Delete a DRBD. Allowed arguments are:

=over 4

=item local => 1

Delete locally only

=item tag => I<tag>

Tag of the renamed logical volume after $drbd is deleted. Defaults
to C<deleted>.

=back


=item $drbd->init();

Initialize the DRBD


=item $drbd->resize($size);

Resize $drbd's lower level devices and then itself. Only send resize
request to $drbd if $size is not passed.


=item $ll_dev_hashref = $drbd->ll_dev_snapshot(%opts);

Snapshot the ll_devs of $drbd. Returns a hash of lower level devices as {
I<hostname> => $ll_dev, ... }.

Allowed arguments are:

=over 4

=item snap_local => 1

Snapshot locally only

=item snap_remote => 1

Snapshot remotely only

=item date => I<date>

Override the date. Format is C<YY-mm-dd-HH-MM-SS>

=item tag => I<tag>

The tag of the snapshot. Defaults to C<manual>

=item name => I<name>

The name to give the snapshot. This option is mutually exclusive with
date and name.

=back

All non-drbd options are passed to $ll_dev->snapshot. For example,
see L<Redmirror::Device::Disk::DM::LVM::LV::Thin>


=item my $snapshot = $drbd->snapshot(%opts);

Snapshot $drbd, and optionally return a new DRBD object.

Available options:

=over 4

=item clone => 1

Return a cloned DRBD object. If this option is not passed or set to 0,
only snapshot the lower level devices and return true on success.

=back

See ll_dev_snapshot for additional options.


=item my $status = $drbd->status();

Returns the status of $drbd as a I<HASHREF>. Fields include flags_susp,
pdsk, disk, volume, res_name, minor, flags_aftr_isp, resynced_percent,
flags_peer_isp, sh_status_process, cstate, peer, known, role, and
flags_user_isp


=item my $cstate = $drbd->cstate();

Returns the cstate of $drbd


=item my $dstate = $drbd->dstate();

Returns the dstate of $drbd


=item $drbd->up_noconnect();

Up $drbd without connecting it


=item $drbd->up();

Up $drbd


=item $drbd->down();

Down $drbd


=item $drbd->connect(%opts);

Allowed options are:

=over

=item 'ping-timeout' => I<timeout>

The time the peer has time to answer to a keep-alive packet. The default
is defined by the system DRBD configuration.

=item 'ping-int' => I<int>

If the TCP/IP connection linking a DRBD device pair is idle for more
than time seconds, DRBD will generate a keep-alive packet to check if its
partner is still alive. The default is defined by the system DRBD configuration.

=item 'discard-my-data' => 1

Discard data on connect, forcing a resync.

=back


=item $drbd->disconnect();

Disconnect $drbd


=item $drbd->primary();

Primary $drbd


=item $drbd->secondary();

Secondary $drbd


=item $drbd->attach();

Attach $drbd's ll_dev


=item $drbd->detach();

Detach $drbd's ll_dev


=item $drbd->adjust();

Adjust $drbd


=item $drbd->new_current_uuid();

Clear the bitmap and generate a new UUID for $drbd


=item my $ll_dev = $drbd->get_ll_dev();

Get the lower level device of $drbd


=item my @hosts = $drbd->get_hosts();

Return the hostnames of hosts configured for $drbd


=item my $remote_host = $drbd->get_remote_hosts();

Returns an array of remote hosts if wantarray, otherwise returns the first detected remote host.


=item my $port = $drbd->get_port();

Return the port of $drbd


=item my $minor = $drbd->get_minor();

Return the minor of $drbd


=item my $secret = $drbd->get_secret();

Return the secret of $drbd


=item my $drbd = Redmirror::Device::Disk::DRBD->get_drbd_by_name($name);

Returns a DRBD of the name $name


=item $drbd->waitfor();

Wait for $drbd's statuses to change to the values provided. Allowed
arguments are:

=over 4

=item disk => I<value>

Valid values are UpToDate, Outdated, Inconsistent, Diskless, DUnknown
and Consistent.

=item pdsk => I<value>

Valid values are the same as for disk

=item cstate => I<value>

Valid values are Connected, StandAlone, WFConnection, SyncSource,
SyncTarget, PausedSyncS, PausedSyncT, VerifyS, VerifyT, and Unconfigured.

=item role => I<value>

Valid values are Primary, Secondary, and Unknown

=item peer => I<value>

Valid values are the same as for role

=back


=item $drbd->disk_options(%opts);

Change the disk options of $drbd. Format is I<option> => I<value>. See L<drbd.conf(5)>.


=item $drbd->net_options(%opts);

Change the net options of $drbd. Format is I<option> => I<value>. See L<drbd.conf(8)>.


=item my $drbds = Redmirror::Device::Disk::DRBD::sh_status();

Returns a hashref of the status of all DRBDs in the format $drbds->{I<res>}->{I<var>} = I<val>

=back
