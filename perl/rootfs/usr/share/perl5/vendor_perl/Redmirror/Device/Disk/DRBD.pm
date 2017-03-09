use strict;
use warnings;

#use NetAddr::IP;

=head1 DRBD.pm
=cut

package Redmirror::Device::Disk::DRBD;
use parent 'Redmirror::Device::Disk';

use Redmirror::Common qw/popen throw Debug/;
use XML::LibXML::Simple;
use Sys::Hostname;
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
	}
	
	$class->SUPER::new(dev => "/dev/drbd/by-res/$name", %args);
}

sub snapshot
{
	my ($self, %args) = @_;

	$args{date} //= strftime('%Y-%0m-%0d-%0H-%0M-%0S', localtime());

	my $snap_local = $args{snap_local};
	delete($args{snap_local});

	my $snap_remote = $args{snap_remote};
	delete($args{snap_remote});

	my $localhost = hostname();

	foreach my $host ($self->get_hosts()) {
		next if $snap_local && $host ne $localhost;
		next if $snap_remote && $host eq $localhost;

		my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $self);
		my $ll_dev_api = $drbd_api->get_ll_dev();
		$ll_dev_api->snapshot(%args);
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
	my $self = shift;

	system('drbdadm', 'connect', "minor-$self->{minor}");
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
	my $self = shift;

	system('drbdadm', 'primary', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub secondary
{
	my $self = shift;

	system('drbdadm', 'secondary', "minor-$self->{minor}");
	return ($? >> 8) == 0;
}

sub get_ll_dev
{
	my $self = shift;

	my $ll_dev = popen(qw/drbdadm sh-ll-dev/, $self->{name});
	chomp($ll_dev);

	$self->{ll_dev} = $ll_dev;

	return Redmirror::Device::Disk::detect(dev => $ll_dev);
}

sub get_hosts
{
	my $self = shift;

	my $xml = $self->_get_xml();

	return keys($xml->{host});
}

sub _get_xml
{
	my $self = shift;

	open(my $in, "drbdadm dump-xml $self->{name} |")
		or throw("Could not run drbdadm dump-xml $self->{name}: $!");

	my $xml_raw;
	{ local $/; $xml_raw = <$in>; }
	close($in);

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

1;

=pod Old code, might be useful

our $START_PORT = 7700;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name		=> 'name_t',
		hosts		=> 'ARRAY',
		disks		=> 'HASH',
		network		=> 'ip4_t',
		secret		=> 'freetext_t',
	};
}

sub _class_templates
{
	return {
		resource => q(
resource $resource {
	net {
		shared-secret $secret;
	}
	$host1
	$host2
}),
		host => q(
	on $host {
		device minor $port;
		disk $disk;
		address $ip:$port;
		meta-disk $meta;
	})
	}
}

sub _class_vars_required
{
	return [ qw/name hosts disks/ ];
}

sub new
{
	my $class = shift;
	my %args = @_;

	return $class->SUPER::new(
		secret	=> randbytes_base64(24),
		%args,
	);
}

sub get_host_info
{
	my $self = shift;
	my $host = shift;

	my $template = _get_template('host');

	my %vars = (
		meta => 'internal',
		host => $host->get_hostname(),
		port => __get_next_drbd_port()
	);

	$vars{disk} = $self->{disks}->{ $vars{host} }->get_path();

	foreach my $ip ($host->get_ips()) {
		my $ip_obj = NetAddr::IP->new($ip);
		if ($ip_obj->within(NetAddr::IP->new($self->{network}))) {
			$vars{ip} = $ip; 
		}
	}

	if (! $vars{ip}) {
		$self->throw('Host ' . $host->get_hostname() . ' does not have an IP from the network ' . $self->{network});
	}

	foreach my $var (keys %vars) {
		$template =~ s/\$$var/$vars{$var}/gs;
	}

	return $template;
}

sub save_resource
{
	my $self = shift;
	my $host1 = shift;
	my $host2 = shift;

	my $res_file = '/etc/drbd.d/' . $self->{name} . '.res';
	if (-e "$res_file") {
		$self->throw('Resource ' . $self->{name} . 'already exists!');
	}

	my $template = _get_template('resource');

	my %vars = (
		resource	=> $self->{name},
		secret		=> $self->{secret},
		host1		=> $host1,
		host2		=> $host2
	);

	foreach my $var (keys %vars) {
		$template =~ s/\$$var/$vars{$var}/gs;
	}

	if (open(FH, '>', "$res_file")) {
		print FH "$template\n";
		close(FH); 
	}
	else {
		$self->throw("Couldn't open resource file $res_file!");
	}
}

# Port aquisition needs locking, possibly cluster-wide
sub __get_next_drbd_port
{
	my $ret = $START_PORT;

	my @ports = split /\n/, popen("grep -h '^address' /etc/drbd.d/*.res |cut -d ':' -f2 |tr -d ';' |sort -u ");

	my $match = 1;
	while ($match) {
		$match = 0;

		foreach my $port (@ports) {
			if ($ret eq $port) {
				$match = 1;
				last;
			}
		}
		$ret++ if $match;
	}

	return $ret;
}

sub _get_template
{
	my $type = shift;

	my $templates = _class_templates();

	return $templates->{$type};
}

1;

=cut
