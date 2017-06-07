package Redmirror::Exception;
use parent 'Redmirror::Object';

use strict;
use warnings;
use overload
	'""' => 'stringify';

use Sys::Hostname;
use Data::Dumper;

# 0 - silent
# 1 - message
# 2 - stack trace
# 3 - tainted object
our $DEBUG = 1 if not defined $DEBUG;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(try catch throw);
}

sub _class_vars_serializable
{
	return {
		tainted_obj		=> 'any_t', # The object with information about what was thrown, could be undef.
		message			=> 'freetext_t',
		stack			=> 'ARRAY',
		hostname		=> 'hostname_t',
		exception		=> 'Redmirror::Exception',
		errno			=> 'int_t',
		exception_list	=> 'ARRAY'
	};
}

sub stringify
{
	my $self = shift;

	local $Data::Dumper::Indent = 1;
	local $Data::Dumper::Terse = 1;

	my $ret = '';
	
	if (defined($self->{exception})) {
		$ret .= $self->{exception};
	}

	if (defined($self->{exception_list})) {
		foreach my $e (@{ $self->{exception_list} }) {
			$ret .= $e;
		}
	}

	# Make the message simpler in the $DEBUG = 1 case.
	if ($DEBUG == 1) {
		my $host = ' ';
		if (hostname() ne $self->{hostname}) {
			$host = " [from $self->{hostname}] ";
		}

		$ret .= "Error:$host$self->{message}\n";
	}
	elsif ($DEBUG >= 2) {
		$ret .= "Exception: [$self->{hostname}] $self->{message}\n";
	}

	$ret .= (defined($self->{tainted_obj}) ? "tainted_obj: " . Dumper($self->{tainted_obj}) : '') if $DEBUG >= 3;
	$ret .= "Stack trace:\n" . join("\n", reverse @{$self->{stack}}) . "\n" if $DEBUG >= 2;

	return $ret;
}

sub new
{
	my $class = shift;
	my %args = @_;

	$args{stack} //= _build_stack();

	my $self = $class->SUPER::new(hostname => hostname(), %args);

	return $self;
}

sub message
{
	my $self = shift;

	return $self->{message};
}

sub try(&) {
	eval {
		shift->();
	};
}
sub catch(&) {
	if ($@) {
		if (ref($@) ne __PACKAGE__) {
			$@ = __PACKAGE__->new(message => $@);
		}
		shift->();
	}
}

sub throw
{
	# $arg1 should be considered $self if this is called classfully.
	my ($arg1, @args) = @_;

	if (ref($arg1) eq __PACKAGE__) {
		# Exception objects should never be called with an
		# argument to throw(), since it is simply intended to throw
		# the exception. However, Redmirror::Object must do this
		# during sanitization, so include any passed arguments in
		# the die if they exist.
		if (@args) {
			die $arg1 . join ("\n", @args);
		}
		else {
			die $arg1;
		}
	}

	if (!ref($arg1)) {
		my $obj = [@args] if (@args);
		die Redmirror::Exception->new(
				message => $arg1,
				tainted_obj => $obj,
				errno => int($!),
				$@ ? (exception => $@) : ()
			);
	}

	my $message = shift @args;
	die Redmirror::Exception->new(
			message => $message,
			tainted_obj => $arg1,
			errno => int($!),
			$@ ? (exception => $@) : (),
			@args
		);
}

sub print
{
	my $self = shift;
	my $fh = shift || \*STDERR;

	print $fh $self->{message} . "\n";
}

sub backtrace
{
	my $self = shift;
	my $fh = shift || \*STDERR;

	foreach my $l (reverse @{ $self->{stack} }) {
		print $fh "$l\n";
	}
}

sub _build_stack
{
	my $i = 0;
	my @msg;
	while (my @c = caller($i++)) {
		my @c0 = caller($i);
		my $caller = '';
		$caller = " ($c0[3])" if (@c0);
		push @msg, "  $i. $c[1]:$c[2]:$caller while calling $c[3]";
	}

	return \@msg;
}

1;
__END__
