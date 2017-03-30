use strict;
use warnings;

=head1 DRBD.pm
=cut

package Redmirror::Device::Disk::DRBD;
use parent 'Redmirror::Device::Disk';

use Redmirror::Common qw/popen popen3 throw Debug Error randbytes_base64 redvars/;
use Redmirror::API::Request;
use Redmirror::Template;

use XML::LibXML::Simple;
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

sub _api_local
{
	return { get_name => 1 };
}

sub new
{
	my ($class, %args) = @_;

	if (!defined($args{name}) && defined($args{dev}) && -b $args{dev} && defined($args{minor})) {
		$args{name} = popen('drbdadm', 'sh-resource', "minor-$args{minor}");
		chomp($args{name});
	}

	if (!defined($args{name})) {
		if ($args{dev} =~ m!/dev/drbd/by-res/(.*)$!) {
			$args{name} = $1;
		}
		else {
			throw("Missing required argument name.");
		}
	}

	my $name = $args{name};

	$args{major} = 147;

	if (!defined($args{minor})) {
		$args{minor} = popen('drbdadm', 'sh-minor', $name);
		chomp($args{minor});
		if (($? >> 8) != 0) {
			$class->throw("drbdadm sh-minor $name: $args{minor}");
		}
	}
	
	$class->SUPER::new(dev => "/dev/drbd/by-res/$name", %args);
}

# TODO: get_next_minor/port needs to be locked per host
sub add_res
{
	my ($class, %args) = @_;

	my (%requests, %hostinfo);
	foreach my $host (keys %{ $args{hosts} }) {
		my $req = Redmirror::API::Request->new(host => $host);
		my $drbd_class = $req->add($class);

		$requests{$host} = $req;

		$hostinfo{$host} = { 
				ll_dev	=> $req->add($args{hosts}->{$host})->get_path(),
				# TODO: Address should be taken from Redmirror->get_drbd_local_ip or something.
				address	=> inet_ntoa([ gethostbyname($host) ]->[4])
			};

		# We must double nest iteration over $args{hosts} because we need the minors
		# for each host as defined in the resource files on each host in order to choose
		# a minor that does not conflict anywhere.
		# For example, if hv1 has device-minor:hv2:5 in one resource, but hv2 believes that
		# device-minor 5 is available, then adding that in a new resource definition on hv1
		# would cause a problem like the following:
		#  drbd.d/test-2.res:7: conflicting use of device-minor 'device-minor:hv2:5' ...
		#  drbd.d/test-1.res:7: device-minor 'device-minor:hv2:5' first used here.
		foreach my $h (keys %{ $args{hosts} }) {
			$hostinfo{$host}->{minor}->{$h} = $drbd_class->get_next_minor($h);
			$hostinfo{$host}->{port}->{$h} = $drbd_class->get_next_port($h);
		}
	}

	async_send_requests(values %requests);

	my (%best_port, %best_minor);
	foreach my $host (keys %hostinfo) {
		my $req = $requests{$host};
		$hostinfo{$host}->{ll_dev} = $req->result($hostinfo{$host}->{ll_dev});

		# Resolve the next port/minor issue described above.
		my ($port, $minor) = (-1, -1);
		foreach my $h (keys %{ $args{hosts} }) {
			my $p = Redmirror::API::Request->result($hostinfo{$h}->{port}->{$host});
			my $m = Redmirror::API::Request->result($hostinfo{$h}->{minor}->{$host});

			$port = $p if $p > $port;
			$minor = $m if $m > $minor;
		}

		$best_port{$host} = $port;
		$best_minor{$host} = $minor;
	}

	# Assign the best ports that we found above.
	foreach my $host (keys %{ $args{hosts} }) {
		$hostinfo{$host}->{port} = $best_port{$host};
		$hostinfo{$host}->{minor} = $best_minor{$host};
	}

	my $secret = randbytes_base64(32);
	$secret =~ tr![/=\+]+!!d;
	$secret = substr($secret, 0, 40);

	foreach my $host (keys %{ $args{hosts} }) {
		my $req = Redmirror::API::Request->new(host => $host);
		my $drbd_class = $req->add($class);

		$requests{$host} = $req;

		$drbd_class->write_res(%args, hosts => \%hostinfo, secret => $secret);
	}

	async_send_requests(values %requests);

	return $class->new(name => $args{name});
}

# TODO: get_next_minor/port needs to be locked per host
sub import_res
{
	my ($class, %args) = @_;

	my (%requests, %hosts, $secret);
	foreach my $host (keys %{ $args{hosts} }) {
		my $req = Redmirror::API::Request->new(host => $host);

		my ($minor, $port);
		if ($host eq hostname()) {
		 	my $drbd_class = $req->add($class);
			$minor = $drbd_class->get_next_minor();
			$port = $drbd_class->get_next_port();
		}
		else {
			my $drbd = $req->add($class)->get_drbd_by_name($args{name});
			$minor = $drbd->get_minor();
			$port = $drbd->get_port();
			$secret //= $drbd->get_secret();
		}

		$requests{$host} = $req;

		# If the DRBD already exists, reuse its major/minor. This function can be
		# called multiple times on an existing DRBD to regenerate the resource file
		# for the purposes of things like changing hosts.

		$hosts{$host} = { 
			minor	=> $minor,
			port	=> $port,
			ll_dev	=> $req->add($args{hosts}->{$host})->get_path(),
			# TODO: Address should be taken from Redmirror->get_drbd_local_ip or something.
			address	=> inet_ntoa([ gethostbyname($host) ]->[4])
		}
	}

	async_send_requests(values %requests);

	$secret = Redmirror::API::Request->result($secret);

	foreach my $host (keys %hosts) {
		my $req = $requests{$host};
		$hosts{$host}->{minor} = $req->result($hosts{$host}->{minor});
		$hosts{$host}->{port} = $req->result($hosts{$host}->{port});
		$hosts{$host}->{ll_dev} = $req->result($hosts{$host}->{ll_dev});
		$hosts{$host}->{secret} = $secret;
	}

	$class->write_res(%args, hosts => \%hosts, secret => $secret);

	return $class->new(name => $args{name});
}

# Must be called classfully even if there is no object (i.e. Redmirror::Device::Disk::DRBD->write_res();)
sub write_res
{
	my ($class, %args) = @_;

	my ($res_file, $template);

	if (!defined($args{name})) {
		throw("Resource name is required to add a resource.");
	}

	if ($args{name} !~ m/^[a-zA-Z0-9_-]+$/) {
		throw("Resource name contains illegal characters.");
	}

	$res_file = "/etc/drbd.d/$args{name}.res";

	if (!$args{overwrite} && -e $res_file) {
		throw("Resource file $res_file already exists.");
	}

	my $num = 0;
	foreach my $host (keys %{ $args{hosts} }) {
		next unless defined $args{hosts}->{$host};

		$num++;
		$args{"host$num"} = $host;
		$args{"host${num}_port"} = $args{hosts}->{$host}->{port};
		$args{"host${num}_minor"} = $args{hosts}->{$host}->{minor};
		$args{"host${num}_address"} = $args{hosts}->{$host}->{address};
		$args{"host${num}_ll_dev"} = $args{hosts}->{$host}->{ll_dev};
	}
	delete $args{hosts};

	$template = Redmirror::Template::parse_template('drbd', undef, %args);

	open(my $fh, '>', $res_file)
		or throw("Couldn't write resource file for $args{name}.");
	
	print $fh $template;

	close($fh);
}

sub delete
{
	my $self = shift;

	my $rename_date = Redmirror::Device::Disk::_snapshot_date();

	foreach my $host ($self->get_hosts()) {
		my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $self);

		eval {
			my $ll_dev_api = $drbd_api->get_ll_dev();

			$drbd_api->down() || $self->throw("Unable to down $self->{name} on $host");

			my $new_name = Redmirror::Device::Disk::_snapshot_name(
				name => $ll_dev_api->get_name(), tag => 'deleted', date => $rename_date);
			$ll_dev_api->rename($new_name);
		};
		Error($@) if $@;

		$drbd_api->delete_res();
	}

	return 1;
}

sub delete_res
{
	my $self = shift;

	return unlink('/etc/drbd.d/' . $self->{name} . '.res');
}

sub init
{
	my $self = shift;

	my %vars = redvars('^DRBD_AL');

	my $txt = '';
	popen3([ qw/drbdadm -- --force wipe-md/, $self->{name} ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}

	$txt = '';
	popen3([ qw/drbdadm -- --force --peer-max-bio-size 1M/,
			'--al-stripes', $vars{DRBD_AL_STRIPES},
			'--al-stripe-size-kB', $vars{DRBD_AL_STRIPE_SIZE_KB},
			'create-md', $self->{name} ],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

sub resize
{
	my $self = shift;

	my %vars = redvars('^DRBD_AL');

	my $txt = '';

	popen3([ qw/drbdadm --/,
			'--al-stripes', $vars{DRBD_AL_STRIPES},
			'--al-stripe-size-kB', $vars{DRBD_AL_STRIPE_SIZE_KB},
			'--assume-clean', 'resize', $self->{name} ],
		undef, \$txt, \$txt
	);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

sub snapshot
{
	my ($self, %args) = @_;

	$args{date} //= Redmirror::Device::Disk::_snapshot_date();

	my $snap_local = $args{snap_local};
	delete($args{snap_local});

	my $snap_remote = $args{snap_remote};
	delete($args{snap_remote});

	my $localhost = hostname();

	foreach my $host ($self->get_hosts()) {
		next if $snap_local && $host ne $localhost;
		next if $snap_remote && $host eq $localhost;

		eval {
			my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $self);
			my $ll_dev_api = $drbd_api->get_ll_dev();
			$ll_dev_api->snapshot(%args);
		};
		Error($@) if $@;
	}
}

sub status
{
	my $self = shift;

	my $status = popen('drbdsetup', 'sh-status', $self->{minor});

	my %status;
	foreach my $x (split(/\s+/s, $status)) {
		my ($var, $val) = split(/=/, $x);
		$var =~ s/^_//;
		$status{$var} = $val;
	}

	return \%status;
}

sub cstate
{
	my $self = shift;

	my $cstate = popen('drbdsetup', 'cstate', $self->{minor});
	chomp($cstate);

	return $cstate;
}

# Returns state as "disk/pdsk", for example "UpToDate/UpToDate"
sub dstate
{
	my $self = shift;

	my $dstate = popen('drbdsetup', 'dstate', $self->{minor});
	chomp($dstate);

	return $dstate;
}

sub up_noconnect {
	my $self = shift;

	my $ret = 1;
	foreach my $action (qw/new-resource new-minor attach/) {
		system('drbdadm', $action, "minor-$self->{minor}");
		$ret = ($? >> 8) == 0;
		last if !$ret;
	}

	return $ret;
}

sub up
{
	my $self = shift;

	system('drbdadm', 'up', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub down
{
	my $self = shift;

	system('drbdadm', 'down', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub connect
{
	my ($self, %args) = @_;

	my $valid_args = {
		'ping-timeout'	=> 1,
		'ping-int'		=> 1
	};

	my @opts = map { "--$_=$args{$_}" } grep { defined($valid_args->{$_}) } keys %args;

	system('drbdadm', 'connect', "minor-$self->{minor}", @opts);
	return ($? >> 8) == 0;
}

sub disconnect
{
	my $self = shift;

	system('drbdadm', 'disconnect', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub primary
{
	my ($self, $force) = @_;

	system('drbdadm', 'primary', $force ? '--force' : (), "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub secondary
{
	my $self = shift;

	system('drbdadm', 'secondary', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub adjust
{
	my $self = shift;

	system('drbdadm', 'adjust', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub new_current_uuid
{
	my $self = shift;

	system('drbdadm', '--clear-bitmap', 'new-current-uuid', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub get_ll_dev
{
	my $self = shift;

	my $ll_dev = popen(qw/drbdadm sh-ll-dev/, $self->{name});
	chomp($ll_dev);

	$self->{ll_dev} = $ll_dev;

	return Redmirror::Device::Disk->detect(dev => $ll_dev);
}

sub get_hosts
{
	my $self = shift;

	my $xml = $self->_get_xml();

	return keys($xml->{host});
}

# hostname is optional, defaults to hostname() in _xml_get_port
sub get_port
{
	my ($self, $hostname) = @_;

	return _xml_get_port($self->_get_xml(), $hostname);
}

sub get_secret
{
	my $self = shift;

	return _xml_get_secret($self->_get_xml());
}

# Needed for APIs to fetch DRBD objects remotely
# Returns undef if not found.
sub get_drbd_by_name
{
	my ($class, $name) = @_;

	my $minor = popen('drbdadm', 'sh-minor', $name);
	chomp($minor);

	if (($? >> 8) != 0) {
		return undef;
	}

	return $class->new(name => $name, minor => $minor);
}

sub waitfor
{
	my ($self, %args) = @_;

	my $status = $self->status();
	_sh_status_validate(\%args, $status);

	my $done = 1;
	foreach my $arg (keys %args) {
		$done = 0 if lc($status->{$arg}) ne lc($args{$arg});
	}

	return if $done;

	open(my $event, '-|', qw/drbdsetup events/, $self->{name})
		or $self->throw($!);
	my $s = IO::Select->new();
	$s->add($event);

	my $start_time = time();
	my $timeout = $args{timeout};
	$timeout //= 0;
	delete($args{timeout});

	do {
		while ($s->can_read(0)) {
			my $line = <$event>;
			$self->throw("Unexpected close of events file descriptor") if ! defined $line;
		}

		IO::Select::select($s, undef, undef, 1);

		$status = $self->status();

		$done = 1;
		foreach my $arg (keys %args) {
			$done = 0 if lc($status->{$arg}) ne lc($args{$arg});
		}
	} while (!$done && ($timeout == 0 || (time() - $start_time) < $timeout));

	close($event);
}

sub disk_options
{
	my ($self, %args) = @_;

	my $valid_args = {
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

	my @opts = map { "--$_=$args{$_}" } grep { defined($valid_args->{$_}) } keys %args;

	system('drbdadm', 'disk-options', "minor-$self->{minor}", @opts);
	return ($? >> 8) == 0;
}

sub net_options
{
	my ($self, %args) = @_;

	my $valid_args = {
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

	my @opts = map { "--$_=$args{$_}" } grep { defined($valid_args->{$_}) } keys %args;

	system('drbdadm', 'net-options', "minor-$self->{minor}", @opts);
	return ($? >> 8) == 0;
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
	open(my $in, 'drbdadm dump-xml|')
		or throw("Cannot dump DRBD xml: $!");

	my $xml;
	{ local $/; $xml = <$in>; }
	close($in);

	my $resources =  XMLin($xml,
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

sub _get_xml
{
	my $self = shift;

	my $err;
	my $xml_raw = popen3([ qw/drbdadm dump-xml/, $self->{name} ],
		undef, undef, \$err);

	if (($? >> 8) != 0) {
		$self->throw("Could not run drbdadm dump-xml $self->{name}: $!: $err");
	}

	my $xml = XMLin($xml_raw,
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

# The _xml_get_* functions expect XML as presented by $self->_get_xml(),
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
