package Redmirror;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::HV;
use Redmirror::VM;
use Redmirror::API::Client;
use Redmirror::Common;

use Sys::Virt;
use Getopt::Long;
use XML::LibXML::Simple;
use Sys::Hostname;

sub new
{
	my ($class, %args) = @_;

	my $self = bless(\%args, $class);

	return $self;
}

sub _crm_mon
{
	my $self = shift;

	$self->{_crm_mon_xml} = popen(qw/crm_mon -r -X/);

	if (($? >> 8) != 0) {
		die("crm_mon exited with an error. Is pacemaker running?");
	}

	$self->{_crm_mon_xml} = XMLin($self->{_crm_mon_xml}, ForceArray => [ 'node', 'resource' ]);

	my $xml = $self->{_crm_mon_xml};

	if (defined($xml->{resources}) && defined($xml->{resources}->{resource})) {
		$self->{_crm_mon_xml_resources} = $xml->{resources}->{resource};
	}
	else {
		die("Unable to find resource tree from crm_mon.");
	}

	if (defined($xml->{nodes}) && defined($xml->{nodes}->{node})) {
		$self->{_crm_mon_xml_nodes} = $xml->{nodes}->{node};
	}
	else {
		die("Unable to find node tree from crm_mon.");
	}

	return $self->{_crm_mon_xml};

}

sub drbd_snapshot
{
	my ($self, $drbd_name, %args) = @_;

	my $drbd = Redmirror::Device::Disk::DRBD->new(name => $drbd_name);

	foreach my $host ($drbd->get_hosts()) {
		my $drbd_api = Redmirror::API::Client->new(host => $host, obj => $drbd);
		my $ll_dev_api = $drbd_api->get_ll_dev();
		$ll_dev_api->snapshot(%args);
	}
}

=pod Valid filter options. Note that dstate is reported as "disk/pdsk" by `drbdsetup dstate`.
$VAR1 = {
          'flags_susp' => '',
          'pdsk' => 'UpToDate',
          'disk' => 'UpToDate',
          'volume' => '0',
          'res_name' => 'foo',
          'minor' => '7740',
          'flags_aftr_isp' => '',
          'resynced_percent' => '',
          'flags_peer_isp' => '',
          'sh_status_process' => undef,
          'cstate' => 'Connected',
          'peer' => 'Secondary',
          'known' => 'Configured',
          'role' => 'Secondary',
          'flags_user_isp' => ''
        };
=cut

# drbd_list validates options in args against the XML and state data structures.
# If you pass something as an arg that does not exist in the state nore xml
# structure, then it will return an empty list.
sub drbd_list
{
	my ($self, @list) = @_;

	my $args = {};
	if (ref($list[0]) eq 'HASH') {
		$args = shift(@list);
	}

	return () if !@list;

	my $xml = $self->_drbd_xml($args->{cache});
	my $drbds = $self->_drbd_sh_status($args->{cache});

	delete($args->{cache});

	# Populate $xml->{$res}->{obj} as a hash ready for instantiation as a
	# Redmirror::Device::Disk::DRBD object.
	foreach my $drbd_name (keys %{ $xml }) {
		my $drbd = $xml->{$drbd_name};
		my $obj = $drbd->{obj} = {};
		my $ll_dev = [ keys($drbd->{host}->{hostname()}->{volume}) ]->[0];

		$obj->{name} = $drbd_name;
		$obj->{minor} = $drbd->{host}->{hostname()}->{volume}->{$ll_dev}->{device}->[0]->{minor};
		$obj->{ll_dev} = $ll_dev;
		$obj->{hosts} = [ keys($drbd->{host}) ];
	}

	# Return DRBDs by "%vmname"
	my @vm_drbds;
	my @vm_list = @list;
	my @vms = $self->vm_list({ connect => 1 }, grep { $_ =~ s/^%// } @vm_list);
	foreach my $vm (@vms) {
		my @disks = $vm->disks();

		foreach my $disk (@disks) {
			while (defined($disk) && ref($disk) ne 'Redmirror::Device::Disk::DRBD') {
				$disk = $disk->get_ll_dev();
			}

			push @vm_drbds, $disk->{name} if ref($disk) eq 'Redmirror::Device::Disk::DRBD';
		}
	}
	
	my @drbd_list = $self->get_drbds(@list, @vm_drbds);

	# Combine information from `drbdadm dump-xml` with `drbdadm sh-status` so that
	# _drbd_list_match can filter using data from either.
	foreach my $drbd (@drbd_list) {
		foreach my $key (keys %{ $xml->{$drbd}->{obj} }) {
			$drbds->{$drbd}->{$key} = $xml->{$drbd}->{obj}->{$key};
		}
	}

	# Filter the list of DRBDs passed into the resulting list of resource names to
	# instantiate.
	my @drbds = grep { _drbd_list_match($args, $drbds->{$_}) } @drbd_list;

	return map { Redmirror::Device::Disk::DRBD->new( %{ $xml->{$_}->{obj} } ) } @drbds;
}

sub get_drbds
{
	my ($self, @drbds) = @_;

	return $self->_group_buildlist('/etc/redmirror/groups/drbd', $self->{_drbd_xml}, {}, @drbds);
}

sub _drbd_list_match
{
	my ($opt, $h) = @_;

	return 0 unless defined($h);

	foreach my $key (keys %{ $opt }) {
		return 0 if defined($opt->{$key}) && !defined($h->{$key});
		return 0 if (defined($opt->{$key}) && defined($h->{$key}) && lc($opt->{$key}) ne lc($h->{$key}));
	}

	return 1;
}

sub _drbd_sh_status
{
	my $self = shift;
	my $cache = shift;

	if ($cache && defined($self->{_drbd_sh_status})) {
		return $self->{_drbd_sh_status};
	}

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

	$self->{_drbd_sh_status} = $drbds;

	return $drbds;
}

sub _drbd_xml
{
	my ($self, $cache) = @_;

	if ($cache && defined($self->{_drbd_xml})) {
		return $self->{_drbd_xml};
	}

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

	$self->{_drbd_xml} = $resources->{resource};

	return $self->{_drbd_xml};
}

sub hv_list
{
	my ($self, @list) = @_;

	my $args = {};
	if (ref($list[0]) eq 'HASH') {
		$args = shift(@list);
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
	}

	my @hvs = grep { _hv_list_match($args, $xml->{$_}) } $self->get_hvs(@list);

	return map { Redmirror::HV->new( %{ $xml->{$_}->{obj} } ) } @hvs;
}

sub get_hvs
{
	my ($self, @hvs) = @_;

	return $self->_group_buildlist('/etc/redmirror/groups/hv', $self->{_crm_mon_xml_nodes}, {}, @hvs);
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

sub vm_list
{
	my ($self, @list) = @_;

	my $args = {};
	if (ref($list[0]) eq 'HASH') {
		$args = shift(@list);
	}

	return () if !@list;

	$self->_crm_mon();
	my $xml = $self->{_crm_mon_xml_resources};

	my $rsc_location = popen(qw|cibadmin -Q -A //rsc_location|);
	if ($rsc_location !~ /^<xpath-query>/) {
		$rsc_location = '<xpath-query>' . $rsc_location . '</xpath-query>';
	}
	$rsc_location = XMLin($rsc_location, ForceArray => [ 'rsc_location' ]);

	my $vm_assignments;
	foreach my $c (values %{ $rsc_location->{rsc_location} }) {
		if (!defined($vm_assignments->{$c->{rsc}}) || $vm_assignments->{$c->{rsc}}->{score} < $c->{score}) {
			$vm_assignments->{$c->{rsc}} = $c;
		}
	}

	# Filter the resources to process
	my @resources = $self->get_vms(@list);
	@resources = grep { _vm_list_match($args, $xml->{$_}) } @resources;

	my @ret;

	# Add metadata to the object
	foreach my $vm_name (@resources) {
		my $r = $xml->{$vm_name};
		my $obj = $r->{obj} = {};
		$obj->{vm_name} = $vm_name;
		$obj->{vm_running} = $r->{active} eq 'true' ? 1 : 0;
		$obj->{vm_failed} = $r->{failed} eq 'true' ? 1 : 0;
		$obj->{vm_unmanaged} = $r->{managed} eq 'false' ? 1 : 0;

		if ($r->{active} eq 'true') {
			my @a;
			eval{ ($obj->{vm_location}, @a) = keys (%{ $r->{node} || {} }) };
		}
		else {
			$obj->{vm_location} = $vm_assignments->{$vm_name}->{node};
		}
		$obj->{vm_assignment} = $vm_assignments->{$vm_name}->{node};

		# Build the VM object to return;
		my $vm = Redmirror::VM->new( %{ $obj } );
		$vm->{_virt} = $self->_init_libvirt() if $args->{connect};
		push @ret, $vm;
	}

	return @ret;
}

sub get_vms
{
	my ($self, @res) = @_;

	return $self->_group_buildlist('/etc/redmirror/groups/vm', $self->{_crm_mon_xml_resources}, {}, @res);
}

sub libvirt
{
	my $self = shift;

	return $self->_init_libvirt();
}

sub _vm_list_match
{
	my ($opt, $r) = @_;

	return 0 unless defined($r);
	return 0 unless $r->{resource_agent} eq 'ocf::redmirror:vm-drbd';

	return 0 if !$opt->{stopped} && $opt->{host} && !defined $r->{node}->{$opt->{host}};
	return 0 if $opt->{started} && $r->{active} eq 'false';
	return 0 if $opt->{stopped} && !defined($opt->{host}) && $r->{active} eq 'true';
	return 0 if $opt->{stopped} && defined($opt->{host}) && defined($r->{node}) && defined($r->{node}->{$opt->{host}});
	return 0 if $opt->{failed} && $r->{failed} eq 'false';
	return 0 if $opt->{notfailed} && $r->{failed} eq 'true';
	return 0 if $opt->{unmanaged} && $r->{managed} eq 'true';
	return 0 if $opt->{managed} && $r->{managed} eq 'false';

	return 1;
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
				print STDERR "Warning: Group \@$group doesn't exist.\n";
			}
		}
		else {
			push @ret, $r if !$seen->{$r}++;
		}
	}

	return @ret;
}

sub _init_libvirt
{
	my $self = shift;

	return $self->{_virt} if $self->{_virt};
	return $self->{_virt} = Sys::Virt->new(uri => 'qemu:///system');
}

1;
