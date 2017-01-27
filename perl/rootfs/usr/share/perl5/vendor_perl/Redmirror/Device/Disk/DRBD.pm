use strict;
use warnings;

#use NetAddr::IP;

=head1 DRBD.pm
=cut

package Redmirror::Device::Disk::DRBD;
use parent 'Redmirror::Device::Disk';

use Redmirror::Common;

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
