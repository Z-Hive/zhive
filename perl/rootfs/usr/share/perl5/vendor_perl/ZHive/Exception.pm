# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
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

no warnings 'redefine';

# Exceptions are never equal and they are always not equal to anything
# else. These objects are always unique.
use overload
	'ne' => sub { return 1 },
	'eq' => sub { return 0 },
	'""' => \&stringify;

use Data::Dumper;
use Sys::Hostname;
use Sys::Syslog qw(:standard :macros);

our $DEBUG;
our $LOG_TO_SYSLOG;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(
		try
		catch
		throw
		Log
		Warn
		LOG_EMERG
		LOG_ALERT
		LOG_CRIT
		LOG_ERR
		LOG_WARNING
		LOG_NOTICE
		LOG_INFO
		LOG_DEBUG
	);

	# 0 - silent
	# 1 - message
	# 2 - stack trace
	# 3 - tainted object
	our $DEBUG //= 1;
	our $LOG_TO_SYSLOG = 0;
}

END {
	closelog() if $LOG_TO_SYSLOG;
}

$SIG{__DIE__} //=
	sub
	{
		# In eval
		if ($^S) {
			if (ref($_[0])) {
				if (ref($_[0]) eq 'ZHive::Exception') {
					die $_[0];
				}
				else {
					# Only pass obj for ZHive::Object subclasses; opaque XS objects
					# (e.g. Sys::Virt::Error) have no TO_JSON and cause a JSON
					# serialization cascade when stored on the exception.
					my $is_zhive = eval { $_[0]->isa('ZHive::Object') };
					die _log(message => "$_[0]", ($is_zhive ? (obj => $_[0]) : ()), severity => LOG_DEBUG);
				}
			}
			else {
				# This is a string, just throw as a string
				die _log(message => "$_[0]", severity => LOG_DEBUG);
			}
		}
		else {
			_log(message => "$_[0]", obj => $_[0], severity => LOG_ERR);
			exit 1;
		}
	};

$SIG{__WARN__} //= sub { Warn($_[0], data => \@_) };

$SIG{USR2} = sub { print STDERR "Backtrace trigged by SIGUSR2:\n"; backtrace() };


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
		severity		=> 'int_t',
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

# Throw is basically just die but with some prep for formatting purposes
sub throw
{
	die _log(_prep_to_log(@_), severity => LOG_DEBUG);
}

# Prepare and log message
sub Log
{
	return _log(_prep_to_log_severity(@_));
}

# Prepare and log message with a log level of LOG_WARNING
sub Warn
{
	return _log(_prep_to_log(@_), severity => LOG_WARNING);
}

# Create a backtrace; useful for debugging
sub backtrace
{
	my $fh = shift || \*STDERR;

	my $msg = _build_stack();

	foreach my $l (reverse @{ $msg }) {
		print $fh "$l\n";
	}
}

# Determine and return the configured loglevel
sub loglevel
{
#	require ZHive::Config;

	our $loglevel //= LOG_INFO;

	if ($loglevel >= LOG_DEBUG) {
		# LOG_DEBUG = 7, which is equivalent to $DEBUG = 2,
		# so to convert $loglevel to $DEBUG, subtract 5
		my $debug_level = $loglevel - 5;

		# Only override $DEBUG with the configured loglevel if it is
		# greater than the user specified loglevel
		if ($DEBUG < $debug_level) {
			$DEBUG = $debug_level;
		}

		if ($loglevel > LOG_DEBUG) {
			$loglevel = LOG_DEBUG;
		}
	}

	return $loglevel;
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

# 1. If called as a ZHive::Exception object, just return.
# 2. If called as some other object, then package the message as the fist argument;
#    all other arguments are passed to the ZHive::Exception constructor. "data"
#    is assigned as the object ($o) that called $o->throw().
# 3. If called without a class, message is the first argument; all other arguments
#    are passed to the ZHive::Exception constructor.
sub _prepare_exception
{
	my %args = @_;

	my $class;
	if (defined($args{obj})) {
		$class = ref($args{obj});
	}

	$args{msg_args} //= [];

	if (defined($class)) {
		if ($class eq __PACKAGE__) {
			# Exception objects should never be called with an
			# argument to throw(), since it is simply intended to throw
			# the exception. However, ZHive::Object must do this
			# during sanitization, so include any passed arguments in
			# the die if they exist.
			$args{obj}->{errno} = int($!);
			if (scalar(@{ $args{msg_args} })) {
				return $args{obj} . join ("\n", @{ $args{msg_args} });
			}
			else {
				return $args{obj};
			}
		}
		else {
			return ZHive::Exception->new(
					message => $args{message},
					obj => $args{obj},
					errno => int($!),
					severity => $args{severity},
					(ref($@) eq __PACKAGE__) ? (exception => $@) : (),
					# If throw(severity => foo) is called,
					# then $args{msg_args}->{severity} will
					# override the severity above
					@{ $args{msg_args} }
				);
		}
	}
	else {
		return ZHive::Exception->new(
				message => $args{message},
				errno => int($!),
				severity => $args{severity},
				(ref($@) eq __PACKAGE__) ? (exception => $@) : (),
				# If throw(severity => foo) is called,
				# then $args{msg_args}->{severity} will
				# override the severity above
				@{ $args{msg_args} }
			);
	}
}

sub _log
{
	my %args = @_;
	my $exception = _prepare_exception(%args);

	if ($args{severity} <= loglevel()) {
		if ($LOG_TO_SYSLOG) {
			our $open_log;
			if (! defined($open_log) || $open_log != $$) {
				# If we forked then the connection is lost, so reconnect
				if (defined($open_log) && $open_log != $$) {
					closelog();
				}

				openlog("zhive", "ndelay,pid", LOG_USER);
				$open_log = $$;
			}

			my $severity = $args{severity};
			$severity = 7 if $severity > 7;

			# This loop is necessary for readability as newline
			# characters are not respected in syslog
			foreach my $line (split("\n", "$exception")) {
				syslog($severity, $line);
			}
		}
		else {
			print STDERR $exception;
		}
	}

	return $exception;
}

# Determine if @args contains an object and shift it off
sub _obj_shift
{
	my @args = @_;

	my $self;
	if (ref($args[0])) {
		$self = shift(@args);
	}

	return (obj => $self, args => \@args);
}

# Parse the arguments and break them up into their parts
sub _prep_to_log
{
	my %args = _obj_shift(@_);

	my @args = @{ $args{args} };
	my $message = shift(@args);
	my @msg_args = @args;

	return (obj => $args{obj}, message => $message, msg_args => \@msg_args);
}

# Same as above, except that there is a log severity that needs to be
# shifted off the arguments
sub _prep_to_log_severity
{
	my %args = _obj_shift(@_);

	my @args = @{ $args{args} };

	my $severity = shift(@args);
	my $message = shift(@args);
	my @msg_args = @args;

	return (obj => $args{obj}, severity => $severity, message => $message, msg_args => \@msg_args);
}

# Build a stacktrace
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
	our $depth++;

	my $self = shift;

	my $ret = '';
	my %prefix = (
		0 => 'Emergency',
		1 => 'Alert',
		2 => 'Critical',
		3 => 'Error',
		4 => 'Warning',
		5 => 'Notice',
		6 => 'Info',
		7 => 'Debug'
	);

	$self->{severity} //= -1;

	my $prefix = $prefix{$self->{severity}};
	$prefix //= "Unknown[$self->{severity}]";

	if (defined($self->{exception})) {
		$ret .= $self->{exception};
		if (! ref($self->{exception})) {
			$ret .= "\n";
		}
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

		$ret .= "$prefix:$host$self->{message}\n";
	}
	elsif ($DEBUG >= 2) {
		$ret .= "$prefix: [$self->{hostname}] $self->{message}\n";
	}

	if ($DEBUG >= 3) {
		$ret .= (defined($self->{obj}) ? "obj: " . $d_obj->Dump() : '');
		$ret .= (defined($self->{data}) ? "data: " . $d_data->Dump() : '');
	}
	$ret .= "Stack trace:\n" . join("\n", reverse @{$self->{stack}}) . "\n" if $DEBUG >= 2;

	$depth--;

	$ret =~ s/\n/("  " x $depth) . "\n"/seg;

	return $ret;
}

1;
__END__

=head1 NAME

ZHive::Exception - Exception handling and logging for ZHive


=head1 SYNOPSIS

    use ZHive::Exception;

    try {
        throw("Something went wrong", data => \%info);
    };
    catch {
        Warn("Caught exception: $_");
    };


=head2 Parent

L<ZHive::Object>


=head2 Exported Functions

=over 4

=item try { BLOCK };

Evaluates the given block and catches any exceptions thrown within it. Returns
the result of the block if successful. Must be followed by a catch block to
handle exceptions.


=item catch { BLOCK };

Handles exceptions from a preceding try block. The exception is available in
C<$_> and C<$@>. The block is only executed if an exception was thrown.


=item throw(I<$message>[, I<%opts>]);

Throws an exception with the given message. Creates a ZHive::Exception object
and dies with it.

Options:

=over 4

=item B<data> I<$data>

Arbitrary data to attach to the exception for debugging.

=item B<obj> I<$obj>

An object related to the exception.

=item B<severity> I<$level>

Syslog severity level (e.g. LOG_ERR, LOG_WARNING). Defaults to LOG_DEBUG.

=back


=item Log(I<$message>[, I<%opts>]);

Logs a message without throwing an exception. Accepts the same options as throw().


=item Warn(I<$message>[, I<%opts>]);

Logs a warning message. Accepts the same options as throw(). This is the
default handler for Perl warnings.

=back


=head2 Methods

=over 4

=item my $exception = ZHive::Exception->new(I<%args>);

Creates a new exception object. Typically not called directly - use throw() instead.


=item my $msg = $exception->message();

Returns the exception message string.


=item backtrace();

Prints a stack backtrace to STDERR. Can be triggered by sending SIGUSR2 to
the process.


=item my $level = loglevel(I<$level>);

Gets or sets the logging level when running as a daemon. Returns the current level.


=item $exception->print();

Prints the exception to STDERR with stack trace and debugging information,
controlled by the $ZHive::Exception::DEBUG level.


=item my $str = $exception->stringify();

Returns a string representation of the exception including message, stack
trace, and attached data, formatted according to the DEBUG level.

=back

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut
