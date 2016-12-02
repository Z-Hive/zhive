package Redmirror;

use strict;
use warnings;

use Redmirror::VM;

use Getopt::Long;
use XML::LibXML::Simple;
use Data::Dumper;

sub new
{
	my ($class, %args) = @_;

	my $self = bless(\%args, $class);

	return $self;
}

sub vm_list
{
	my ($self, $args, @list) = @_;

	my $xml = popen(qw/crm_mon -r -X/);
	$xml = XMLin($xml, ForceArray => [ 'node' ]);

	if (defined($xml->{resources}) && defined($xml->{resources}->{resource})) {
		$xml = $xml->{resources}->{resource};
		$self->{xml} = $xml;
	}
	else {
		die("Unable to find resource tree from crm_mon.");
	}

	my $rsc_location = popen(qw|cibadmin -Q -A //rsc_location|);
	$rsc_location = XMLin($rsc_location);

	my $vm_assignments;
	foreach my $c (values %{ $rsc_location->{rsc_location} }) {
		if (!defined($vm_assignments->{$c->{rsc}}) || $vm_assignments->{$c->{rsc}}->{score} < $c->{score}) {
			$vm_assignments->{$c->{rsc}} = $c;
		}
	}

	# Filter the resources to process
	my @resources = $self->get_vms(@list);
	@resources = grep { _vm_list_match($args, $xml->{$_}) } @resources;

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
	}

	return map { Redmirror::VM->new( %{ $xml->{$_}->{obj} } ) } @resources;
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
	return 0 if $opt->{unmanaged} && $r->{managed} eq 'true';

	return 1;
}

sub get_vms
{
	my ($self, @res) = @_;

	return $self->_get_vms({}, @res);
}

sub _get_vms
{
	my ($self, $seen, @resources) = @_;
	my $xml = $self->{xml};
	my @ret;

	foreach my $r (@resources) {
		if ($r eq '@all') {
			push @ret, sort grep { !$seen->{$_}++ } keys (%$xml);
		}
		elsif ($r =~ /^\@/) {
			next if $seen->{$r}++;	# Actually, this is a group, but no cycles...

			my $group = $r;
			$group =~ s/^\@//;

			my @resources;
			if (open(my $in, '<', "/etc/redmirror/groups/$group")) {
				@resources = <$in>;
				chomp foreach (@resources);
				push @ret, $self->_get_vms($seen, @resources);
				close($in);
			}
			else {
				warn "Unable to open /etc/redmirror/groups/$group: $!";
			}
		}
		else {
			push @ret, $r if !$seen->{$r}++;
		}
	}

	return @ret;
}

sub popen
{
	my @args = @_;
	my $output = "";
	my $o;

	my $child_pid = open($o, "-|");

	if (!defined $child_pid) {
		Error("Could not fork: $!(" . join(" ", @args) . ")");
		return undef;
	}

	if ($child_pid) {
		while (<$o>) {
			$output .= $_;
		}
		close($o);
	}
	else {
		open(STDERR, ">&", STDOUT);
		close(STDIN);
		exec @args;
	}

	return $output;
}

1;
