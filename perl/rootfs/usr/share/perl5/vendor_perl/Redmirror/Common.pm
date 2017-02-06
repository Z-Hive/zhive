use strict;
use warnings;

package Redmirror::Common;

use MIME::Base64;

use POSIX;

my %logfiles;
our $DEBUG = 1;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(redvars itoa26 atoi26 randbytes_base64 popen hashdive Backtrace Debug Error);
	@EXPORT_OK = (@EXPORT, 'throw');

	foreach (qw/debug error warning log/) {
		$logfiles{$_} = *STDOUT;
	}
	$logfiles{fatal} = *STDERR;
	$logfiles{debug} = *STDERR;
}

END {
	foreach (keys(%logfiles)) {
		close($logfiles{$_});
	}
}
=pod
$SIG{__DIE__} =
	sub
	{
		die @_ if ($^S); # If this is called within an eval, die like normal.
		if (!$^S && ref($@) ne 'Redmirror::Exception')
		{
			Debug("SIGDIE: ", \@_) if ();
			Backtrace() if (!$^S);
		}
	};
=cut
sub Backtrace
{
	my $noprint = shift;

	my $fh = $logfiles{debug};

	my $i = 0;
	my @msg;
	while (my @c = caller($i++)) {
		my @c0 = caller($i);
		my $caller = '';
		$caller = " ($c0[3])" if (@c0);
		push @msg, "  $i. $c[1]:$c[2]:$caller while calling $c[3]";
	}
	if (tell($fh) > 0 && ! $noprint) {
		print $fh "$_\n" foreach (reverse @msg);
	}

	return @msg;
}

sub Debug
{
	return if not $DEBUG;

	my @a = @_;

	@a=('nil') if (!@a);
	my $dumper = Data::Dumper->new(\@a);
	$dumper->Terse(1)->Indent(1);


	my @c = caller;

	my @c1 = caller(0);
	my @c2 = caller(1);

	my $calling_sub;
	if (@c2)
	{
		$c2[3] =~ s/^.*:://;
		$calling_sub = "($c2[3]) ";
	}
	else
	{
		$calling_sub = '';
	}

	$c[0] =~ s/::/\//g;
	my $fh = $logfiles{debug};

	my $pad = "D " . strftime("%F %H:%M:%S", localtime) . " $c[0]:$c[2]: ";

	my $dump = $dumper->Dump;
	my $count = 0;
	$count++ while ($dump =~ /\n/g);
	$dumper->Pad("  ") if ($count > 1);


	$dumper->Reset();
	print $fh $pad . "$calling_sub" . $dumper->Dump;
}

sub Error
{
	my $fh = $logfiles{error};
	print $fh "Error: " . join(' ', @_) . "\n";
}

sub Fatal
{
	my $fh = $logfiles{fatal};
	print $fh "Fatal: " . join(' ', @_) . "\n";

	Backtrace();

	exit 1;
}

sub redvars
{
	my $exp = shift;
	our $cache;

	if (!defined($exp)) {
		# only get lines with a single '='
		$exp = '^[^=]+=[^=]+$';
	}
	
	if (!defined($cache->{$exp})) {
		$cache->{$exp} = [ map { split(/=/) } grep { /$exp/ } split(/\n/, popen('/usr/libexec/redvars')) ];
	}

	return @{ $cache->{$exp} };
}

sub itoa26
{
	my $n = shift;
	my $s = "";

	while ($n > 0){
		my $r = ($n - 1) % 26;
		$s = chr($r + 97) . $s;
		$n = int(($n - $r) / 26);
	}

	return $s;
}

sub atoi26
{
	my $s = shift;

	my %a;
	my $n = 1;
	foreach ('a'..'z') {
		$a{$_} = $n;
		$n++;
	}

	my $num = 0;
	my $len = length($s);
	while ($len > 0) {
		my $l = substr($s, 0, 1);
		my $n = $a{$l};
		$num += $n * (26 ** ($len - 1));
		$len--;
	}

	return $num;
}

sub randbytes_base64
{
	my $bytes = shift;
	my $eol = shift || '';

	throw("randbytes_base64 requires an argument.") if not $bytes;

	my ($ret, $s);
	if (open(my $r, '/dev/urandom')) {
		my $len;

		do {
			$len = sysread($r, $s, $bytes);
			$ret .= $s;
			$bytes -= $len;
		} while($len && $bytes > 0);

		if ($bytes > 0) {
			throw("Unable to read entropy from /dev/urandom: r => $r, bytes => $bytes, len => $len: $!");
		}

		close($r);
	}

	return encode_base64($s, $eol);
}

sub hashdive
{
	my ($h, @a) = @_;

	my $path = '$h->';
	foreach (@a) {
		while (ref($h) eq 'ARRAY' && @$h == 1) {
			$h = $h->[0];
		}
		if (ref($h) ne 'HASH') {
			Debug("Hashdive: $path is not a hash:", $h);
			#Backtrace();
			return undef;
		}
		if (!defined($h->{$_})) {
			Debug("Hashdive: $path" . "{$_} is not defined.");
			#Backtrace();
			return undef;
		}

		$h = $h->{$_};
		$path = "$path" . "{$_}";
	}
	while (ref($h) eq 'ARRAY' && @$h == 1) {
		$h = $h->[0];
	}

	return $h;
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

sub throw
{
	my $msg = shift;

	my $obj = [@_] if (@_);
	my $e = Redmirror::Exception->new(message => $msg, tainted_obj => $obj);

	$e->throw();
}

1;
