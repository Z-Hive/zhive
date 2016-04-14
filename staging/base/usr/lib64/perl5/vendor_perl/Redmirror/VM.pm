use strict;
use warnings;

package Redmirror::VM;
use base 'Redmirror';
use XML::Simple;
use Sys::Virt;

sub get_types
{
	my $self = shift;

	return {
			%{ $self->SUPER::get_types() }
		};
}

sub get_var_types
{
	my $self = shift;

	return {
			%{ $self->SUPER::get_var_types() },
			name	=> 'name_t',
			memory	=> 'int_t',
			ncpus	=> 'int_t',
			disks	=> 'ARRAY',
			nets	=> 'ARRAY'
		};
}

sub add
{
	my $self = shift;

	my $vmm;

	$vmm->{'local'} = Sys::Virt->new(uri => 'qemu:///system');
	if (ref($vmm->{'local'}) ne 'Sys::Virt') {
		Error("Could not establish local QEMU connection.\n");
		return 0;
	}

	$vmm->{'remote'} = Sys::Virt->new(uri => "qemu+ssh://$self->{'redvars'}->{'REMOTE_HV_IP'}/system");
	if (ref($vmm->{'remote'}) ne 'Sys::Virt') {
		Error("Could not establish local QEMU connection.\n");
		return 0;
	}

	my $cpu;
	$cpu->{'local'} = get_cpu_info($vmm->{'local'});
	$cpu->{'remote'} = get_cpu_info($vmm->{'remote'});

	if ($self->{'ncpus'} > $cpu->{'local'}->{'num'}) {
		Error("Number of CPUs specified exceeds the number of local CPUS: $self->{'ncpus'} vs $cpu->{'local'}->{'num'}");
		return 0;
	}
	if ($self->{'ncpus'} > $cpu->{'remote'}->{'num'}) {
		Error("Number of CPUs specified exceeds the number of remote CPUS: $self->{'ncpus'} vs $cpu->{'local'}->{'num'}");
		return 0;
	}
}

# Get hashdive
sub get_cpu_info
{
	my $vmm = shift;
	my ($capabilities, $xml, $node_info, $cpu);

	$capabilities = $vmm->get_capabilities();
	$xml = XMLin("$capabilities");
	$cpu->{'model'} = $xml->{'host'}->{'cpu'}->{'model'};

	$node_info = $vmm->get_node_info();
	$cpu->{'num'} = $node_info->{'cpus'};

	return $cpu;
}

1;
