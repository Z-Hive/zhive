use strict;
use warnings;

package Redmirror;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = qw(Exporter);
	@EXPORT_OK = @EXPORT = qw(popen Error);
}

sub get_types
{
	return {
			int_t			=> qr(^\d+$),
			path_relative_t	=> qr(^(/?[a-zA-Z0-9._-]+)+$),
			path_t			=> qr(^(/[a-zA-Z0-9._-]+)+$),
			name_t			=> qr(^[a-zA-Z0-9_.-]+$)
		 };
}

sub get_var_types
{
	return {
			redvars	=> 'HASH'
		};
}

sub new
{
	my $class = shift;
	my %args = @_;
	my $self = \%args; # Use attributes supplied in the first argument hashref
	# require $class;
	bless $self, $class;
	$self->get_redvars();
	if ($self->sanitize_data()) {
		return $self;
	}
    else {
#        Error("Failed sanatization", $self);
        return undef;
    }
}

sub get_redvars
{
	my $self = shift;

	my $raw_vars = popen('/usr/libexec/redvars');
	foreach my $line (split /\n/, $raw_vars) {
		 if ($line =~ /^([^=]+)=(.+)$/) {
			 $self->{'redvars'}->{$1} = $2;
		 }
	}
}

sub get_vm
{
	my $self = shift;
	my $name = shift;

	return Redmirror::VM->new(name => $name);
}

sub get_hv
{
	my $self = shift;
	my $name = shift;

	return Redmirror::HV->new(name => $name);
}

sub sanitize_data
{
	my $self = shift;
	my $class = ref($self);

	my $types = $self->get_types();
	my $var_types = $self->get_var_types();

	my $ret = 1;
	foreach my $key(keys %{$self}) {
		my ($expected_type, $type);
		my $data = $self->{$key};

		next if !defined $data;

		$expected_type = $var_types->{$key};
		if (!$expected_type) {
			Error("$class\->$key does not have a defined type.");
			$ret = 0;
			next;
		}
		$type = ref($data);
		if ($type) {
			if ($expected_type ne $type) {
				Error("$class\->$key expects type '$expected_type', but found type '$type'.");
				$ret = 0;
			}
		}
		else {
			if (!defined($types->{ $expected_type })) {
				Error("$class\->$key is defined to use type '$expected_type', which is not a defined type.");
				$ret = 0;
				next;
			}

			if ($data !~ m[$types->{ $expected_type }]) {
				Error("$class\->$key failed sanitization for type '$expected_type': $data");
				$ret = 0;
			}
		}
	}

#	if (ref($self) ne 'Redmirror') {
#		return $ret && $self->SUPER::sanitize_data();
#	}

	return $ret;
}

sub popen
{
	my @args = @_;
	my $output = '';

	my $child_pid = open(O, '-|');

	if (!defined $child_pid) {
		Error("Could not fork: $!(" . join(' ', @args) . ')');
		return undef;
	}

	if ($child_pid) {
		while (<O>) {
			$output .= $_;
		}
		close(O);
	}
	else {
		open STDERR, '>&', STDOUT;
		close STDIN;
		exec @args;
	}

	return $output;
}


sub Error
{
	print STDERR "Error: " . join(' ', @_) . "\n";
}

1;
