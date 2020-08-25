# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# This file is part of ZHive.
#
# ZHive is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# ZHive is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with ZHive.  If not, see <http://www.gnu.org/licenses/>.

package ZHive::Exception;
use parent 'ZHive::Object';

use strict;
use warnings;

# Exceptions are never equal and they are always not equal to anything
# else. These objects are always unique.
use overload
	'ne' => sub { return 1 },
	'eq' => sub { return 0 },
	'""' => \&stringify;

use Sys::Hostname;
use Sys::Syslog;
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

$SIG{__DIE__} //=
	sub
	{
		if (ref($_[0])) {
			if (ref($_[0]) eq 'ZHive::Exception') {
				die $_[0];
			}
			else {
				# This is a ref, let is stringify
				throw("$_[0]");
			}
		}
		else {
			# This is a string, just throw as a string
			throw($_[0]);
		}
	};

$SIG{USR2} = sub { print STDERR "Backtrace trigged by SIGUSR2:\n"; backtrace() };

#$SIG{__WARN__} //= $SIG{__DIE__};

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	return {
		data			=> 'any_t',			# The arbitrary data passed by the caller of throw.
		obj				=> 'any_t',			# The object with information about what was thrown, could be undef.
		message			=> 'freetext_t',
		stack			=> 'ARRAY',
		hostname		=> 'hostname_t',
		exception		=> 'ZHive::Exception',	# Chained exception, automatically populated if within a catch block
		errno				=> 'int_t',		# POSIX errno at time of throw
		errno_constructor	=> 'int_t',		# POSIX errno at time of instantiation
		exception_list		=> 'ARRAY'		# List of exception objects
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub message
{
	my $self = shift;

	return $self->{message};
}

sub try(&) {
	return eval {
		shift->();
	};
}

# For some reason $@ cannot be evaluated as an expression without
# modifying it's content, so first we assign it to the $exception
# variable.
sub catch(&) {
	my $exception = $@;
	my $ret;

	if ($exception) {
		if (ref($exception) ne __PACKAGE__) {
			$exception = __PACKAGE__->new(message => $exception);
		}
		$@ = $exception;
		$ret = shift->();
	}

	undef($@);

	return $ret;
}

# 1. If called as a ZHive::Exception object, just throw.
# 2. If called as some other object, then package the message as the fist argument;
#    all other arguments are passed to the ZHive::Exception constructor. "data"
#    is assigned as the object ($o) that called $o->throw().
# 3. If called without a class, message is the first argument; all other arguments
#    are passed to the ZHive::Exception constructor.
sub throw
{
	# $arg1 should be considered $self if this is called classfully.
	my ($arg1, @args) = @_;

	if (ref($arg1) eq __PACKAGE__) {
		# Exception objects should never be called with an
		# argument to throw(), since it is simply intended to throw
		# the exception. However, ZHive::Object must do this
		# during sanitization, so include any passed arguments in
		# the die if they exist.
		$arg1->{errno} = int($!);
		if (@args) {
			die $arg1 . join ("\n", @args);
		}
		else {
			die $arg1;
		}
	}

	if (! ref($arg1)) {
		die ZHive::Exception->new(
				message => $arg1,
				errno => int($!),
				(ref($@) eq __PACKAGE__) ? (exception => $@) : (),
				@args
			);
	}

	my $message = shift @args;
	die ZHive::Exception->new(
			message => $message,
			obj => $arg1,
			errno => int($!),
			(ref($@) eq __PACKAGE__) ? (exception => $@) : (),
			@args
		);
}

sub backtrace
{
	my $fh = shift || \*STDERR;

	my $msg = _build_stack();

	foreach my $l (reverse @{ $msg }) {
		print $fh "$l\n";
	}
}

sub log
{
	my ($serverity, $string) = @_;


}

################################################################################
### Class Internal Methods #####################################################
################################################################################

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

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub new
{
	my $class = shift;
	my %args = @_;

	$args{errno_constructor} //= int($!);
	$args{stack} //= _build_stack();
	$args{hostname} //= hostname();

	my $self = $class->SUPER::new(%args);

	return $self;
}

sub print
{
	my $self = shift;
	my $fh = shift || \*STDERR;

	print $fh $self->{message} . "\n";
}

sub stringify
{
	my $self = shift;

	my $ret = '';

	if (defined($self->{exception})) {
		$ret .= "$self->{exception}\n";
	}

	if (defined($self->{exception_list})) {
		foreach my $e (@{ $self->{exception_list} }) {
			$ret .= $e;
		}
	}

	# XML::Twig::Elts are noisy so exclude them below debug level 4.
	my $d_obj = Data::Dumper->new([ $self->{obj} ]);
	$d_obj->Indent(1);
	$d_obj->Terse(1);
	$d_obj->Sortkeys(sub {
		my $h = $_[0];
		if ($DEBUG < 4 && ref($h) eq 'XML::Twig::Elt') {
			$h->{_excluded_} = 'Set $ZHive::Exception::DEBUG >= 4 to dump this object';
			return [ '_excluded_' ];
		}
		else {
			return [ sort(keys(%$h)) ]
		}
	});

	my $d_data = Data::Dumper->new([ $self->{data} ]);
	$d_data->Indent(1);
	$d_data->Terse(1);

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

	if ($DEBUG >= 3) {
		$ret .= (defined($self->{obj}) ? "obj: " . $d_obj->Dump() : '');
		$ret .= (defined($self->{data}) ? "data: " . $d_data->Dump() : '');
	}
	$ret .= "Stack trace:\n" . join("\n", reverse @{$self->{stack}}) . "\n" if $DEBUG >= 2;

	return $ret;
}

1;
__END__
