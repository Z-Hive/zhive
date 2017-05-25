package Redmirror::Common;

use strict;
use warnings;

use Redmirror::Exception;

use IO::Handle;
use IO::Select;
use MIME::Base64;
use POSIX;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(redvars itoa26 randbytes_base64 popen popen3 pid_find Error);
	@EXPORT_OK = (@EXPORT);
}

$SIG{__DIE__} //=
	sub
	{
		die @_ if ($^S); # If this is called within an eval, die like normal.
		if (!$^S && ref($@) ne 'Redmirror::Exception')
		{
			throw($_[0]);
		}
	};

sub Error
{
	print STDERR "Error: " . join(' ', @_) . "\n";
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

sub gcd
{
	my ($a, $b) = @_;

	while (1) {
		if ($a == 0) {
			return $b;
		}
		$b = $b % $a;
		if ($b == 0) {
			return $a;
		}
		$a = $a % $b;
	}
}

sub lcm
{
	my ($a, $b) = @_;

	my $gcd = gcd($a, $b);
	return 0 unless $gcd;

	return $a / $gcd * $b;
}

sub randbytes_base64
{
	my $bytes = shift;
	my $eol = shift || '';

	throw("randbytes_base64 missing argument: Number of bytes") if not $bytes;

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
			throw("Hashdive: $path is not a hash:", $h);
			return undef;
		}
		if (!defined($h->{$_})) {
			throw("Hashdive: $path" . "{$_} is not defined.");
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
	my $output;

	# Avoid being interrupted by some other SIGCHLD handler.
	my $old_sigchld;
	if (defined($SIG{CHLD})) {
		$old_sigchld = $SIG{CHLD};
		$SIG{CHLD} = undef;
	}

	my $child_pid = open(my $o, '-|');

	if (!defined $child_pid) {
		throw("Could not fork: $!(" . join(' ', @args) . ')');
	}
	elsif ($child_pid) {
		$output = '';
		while (<$o>) {
			$output .= $_;
		}
		close($o);
	}
	else {
		open STDERR, '>&', STDOUT;
		close STDIN;
		# NYTProf blows up closing file descriptors, so only do it if NYTProf is not loaded
		if (!defined(&DB::sub)) {
			POSIX::close($_) for 3 .. POSIX::sysconf(&POSIX::_POSIX_OPEN_MAX);
		}
		exec @args;
	}

	$SIG{CHLD} = $old_sigchld if defined($old_sigchld);

	return $output;
}

sub popen3
{
	my ($cmd, $stdin, $stdout, $stderr) = @_;

	if (ref($cmd) ne 'ARRAY') {
		throw("popen3: First argument must be an array.");
	}

	throw('$stdin must be a scalar ref') if defined $stdin and ref($stdin) ne 'SCALAR';
	throw('$stdout must be a scalar or glob ref') if defined $stdout and ref($stdout) ne 'SCALAR' and ref($stdout) ne 'GLOB';
	throw('$stderr must be a scalar or glob ref') if defined $stderr and ref($stderr) ne 'SCALAR' and ref($stderr) ne 'GLOB';

	# Avoid being interrupted by some other SIGCHLD handler.
	my $old_sigchld;
	if (defined($SIG{CHLD})) {
		$old_sigchld = $SIG{CHLD};
		$SIG{CHLD} = undef;
	}

	if (!defined $stdout) {
		$stdout = \my $outfoo;
	}
	if (!defined $stderr) {
		$stderr = \my $errfoo;
	}

	# We don't care what may or may not have been passed to stderr or stdout
	$$stdout = undef if ref($stdout) eq 'SCALAR';
	$$stderr = undef if ref($stderr) eq 'SCALAR';

	pipe(my $out_from_child, my $out_to_parent);
	pipe(my $err_from_child, my $err_to_parent);

	my $pid = open(my $to_child, "|-");
	if (!$pid) {
		close($err_from_child);
		close($out_from_child);

		open(STDOUT, ">&", $out_to_parent); 
		open(STDERR, ">&", $err_to_parent); 

		$out_to_parent->autoflush(1);
		$err_to_parent->autoflush(1);
		# NYTProf blows up closing file descriptors, so only do it if NYTProf is not loaded
		if (!defined(&DB::sub)) {
			POSIX::close($_) for 3 .. POSIX::sysconf(&POSIX::_POSIX_OPEN_MAX);
		}
		exec(@$cmd);
		exit 0;
	}

	close($err_to_parent);
	close($out_to_parent);

	$to_child->autoflush(1);

	my $s = IO::Select->new;

	$s->add($out_from_child);
	$s->add($err_from_child);
	if (defined($stdin) && $stdin ne '') {
		$s->add($to_child);
	}

	do {
		IO::Select->select($s, $s, $s, undef);

		my @readers = $s->can_read(0);
		foreach my $fh (@readers) {
			if ($fh == $out_from_child) {
				my $data;

				my $len = sysread($out_from_child, $data, 65536);
				if ($len) {
					if (ref($stdout) eq 'SCALAR') {
						$$stdout = '' if ! defined $$stdout;
						$$stdout .= $data;
					}
					elsif (ref($stdout) eq 'GLOB') {
						print $stdout $data;
					}
				}
				else {
					$s->remove($out_from_child);
					close($out_from_child);
				}
			}
			elsif($fh == $err_from_child) {
				my $data;

				my $len = sysread($err_from_child, $data, 65536);
				if ($len) {
					if (ref($stderr) eq 'SCALAR') {
						$$stderr = '' if ! defined $$stderr;
						$$stderr .= $data;
					}
					elsif (ref($stderr) eq 'GLOB') {
						print $stderr $data;
					}
				}
				else {
					$s->remove($err_from_child);
					close($err_from_child);
				}
			}
		}

		my @writers = $s->can_write(0);
		foreach my $fh (@writers) {
			if ($fh == $to_child) {
				$to_child->blocking(0);

				my $len = syswrite($to_child, $stdin);
				if ($len) {
					$stdin = substr($stdin, $len);
					if ($stdin eq '') {
						$s->remove($to_child);
						close($to_child);
						$to_child = undef;
					}
					else {
						$to_child->blocking(1);
					}
				}
				else {
					$s->remove($to_child);
					close($to_child);
					$to_child = undef;
				}
			}
		}

		my @except = $s->has_exception(0);
		foreach my $fh (@except) {
			print STDERR "exception on fh=$fh\n";
		}

		if (@except) {
			last;
		}
	} while ($s->count());

	if (defined($to_child)) {
		close($to_child);
	}

	$SIG{CHLD} = $old_sigchld if defined($old_sigchld);

	return $$stdout;
}

sub pid_find
{
	my $regex = shift;

	opendir(my $procs, '/proc') || throw("Could not open /proc");

	my @pids = grep { /^\d+$/ } readdir($procs);

	closedir($procs);

	my @ret;
	foreach my $pid (@pids) {
		open(my $fh, '<', "/proc/$pid/cmdline") || next;

		local $/ = undef;

		my $cmdline = <$fh>;
		$cmdline =~ s/\0/ /gs;

		close($fh);

		if ($cmdline =~ m!$regex!) {
			push @ret, $pid;
		}
	}

	return @ret;
}

1;
__END__
