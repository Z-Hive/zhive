package Redmirror::Exception;
use parent 'Redmirror::Object';

use strict;
use warnings;
use overload
	'""' => 'stringify';

use Redmirror::Common qw//;

use Sys::Hostname;
use Data::Dumper;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(try catch);
}

sub _class_vars_serializable
{
	return {
		tainted_obj	=> 'any_t', # The object with information about what was thrown, could be undef.
		message		=> 'freetext_t',
		stack		=> 'ARRAY',
		hostname	=> 'hostname_t'
	};
}

sub stringify
{
	my ($self) = shift;

	local $Data::Dumper::Indent = 1;
	local $Data::Dumper::Terse = 1;

	return "Exception: [$self->{hostname}] $self->{message}\n"
		. (defined($self->{tainted_obj}) ? "tainted_obj: " . Dumper($self->{tainted_obj}) : '')
		. "Stack trace:\n"
		. join("\n", reverse @{$self->{stack}}) . "\n";
}

sub new
{
	my $class = shift;
	my %args = @_;

	$args{stack} = [ Redmirror::Common::Backtrace('noprint') ];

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
	die shift;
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

1;
