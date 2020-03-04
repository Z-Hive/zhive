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

package ZHive::Common;

use strict;
use warnings;

use ZHive::Exception;

use Fcntl;
use IO::Handle;
use IO::Select;
use MIME::Base64;
use POSIX;
use Switch;

BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(gc_prefix atoi26 itoa26 randbytes_base64 read_json pipeline_exec popen popen3 pid_find convert_to_bytes Error);
	@EXPORT_OK = (@EXPORT);
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub Error
{
	print STDERR "Error: " . join(' ', @_) . "\n";
}

sub convert_to_bytes
{
	my ($size, $unit) = @_;

	if (! defined($size)) {
		throw("ZHive::Common::convert_to_bytes: Missing size.");
	}

	if (! defined($unit)) {
		throw("ZHive::Common::convert_to_bytes: Missing unit.");
	}

	my $multiplier = 1;

	switch (lc($unit)) {
		case 'b' { $multiplier = 1 }
		case 's' { $multiplier = 512 }
		case 'k' { $multiplier = 1024 }
		case 'm' { $multiplier = 1024 * 1024 }
		case 'g' { $multiplier = 1024 * 1024 * 1024 }
		case 't' { $multiplier = 1024 * 1024 * 1024 * 1024 }
		case 'p' { $multiplier = 1024 * 1024 * 1024 * 1024 * 1024 }
		case 'e' { $multiplier = 1024 * 1024 * 1024 * 1024 * 1024 * 1024 }
		else { throw("ZHive::Common::convert_to_bytes: Unsupported unit $unit.") }
	};

	return $size * $multiplier;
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
		my $l = substr($s, -$len, 1);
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

# Return the number of common prefix characters in the array passed.
sub gc_prefix
{
	my @list = @_;

	my $first = shift(@list);
	return length($first) if !@list;
	my $i = 0;
	my $count;
	do {
		$count = 0;
		foreach my $e (@list) {
			if (substr($e, $i, 1) eq substr($first, $i, 1)) {
				$count++;
			}
			else {
				last;
			}
		}
		$i++;
	} while ($count == @list);

	return $i-1;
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

sub read_json
{
	require JSON::Relaxed;

	my $json_file = shift;

	my $raw_json;
	if (open(my $fh, '<', $json_file)) {
		local $/;
		$raw_json = <$fh>;
		close($fh);
	}
	else {
		throw("Failed to open file $json_file: $!");
	}

	$raw_json //= '{}';

	my $json = JSON::Relaxed::from_rjson($raw_json);
	if ($JSON::Relaxed::err_id) {
		throw("$json_file: $JSON::Relaxed::err_id: $JSON::Relaxed::err_msg");
	}

	return $json;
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
			throw("Hashdive: $path is not a hash:", data => $h);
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

sub get_sys_mem_kb
{
	if (open(my $fh, '<', '/proc/meminfo')) {
		my $mem;
		while (my $line = <$fh>) {
			if ($line =~ m!^MemTotal:\s+(\d+)\s+kB$!) {
				$mem = $1;
			}
		}
		close($fh);

		if (!defined($mem)) {
			throw("get_sys_mem_kb: Couldn't determine system memory.");
		}

		return $mem;
	}
	else {
		throw("get_sys_mem_kb: Couldn't get meminfo.");
	}
}

sub pipeline_exec
{
	my @pipe = @_;

	my $p;
	my %fds;
	foreach $p (@pipe) {
		my @fds = grep { defined(eval { fileno($_) }) } @$p;
		$fds{$p} = \@fds;
		foreach my $fd (@fds) {
			my $flags = fcntl($fd, F_GETFD, 0) or warn $!;
			fcntl($fd, F_SETFD, $flags & (~FD_CLOEXEC)) or die "Can't set flags: $!\n";
		}

		@$p = map { defined(eval { fileno($_) }) ? "/proc/self/fd/" . fileno($_) : $_ } @$p;
	}

	my ($r_prev, $w_prev);
	$r_prev = \*STDIN;

	while (@pipe > 1) {
		$p = shift(@pipe);
		my ($r, $w);

		# Set up a pipe into the child
		pipe($r, $w);

		if (! fork()) {
			close($r);
			close($w_prev) if $w_prev;

			# Close all FDs not passed to this pipe segment (process)
			foreach my $key (keys(%fds)) {
				next if $key eq $p;
				foreach my $fh (@{ $fds{$key} }) {
					close($fh);
				}
			}

			open(STDIN, '<&', $r_prev);
			open(STDOUT, '>&', $w);
			exec(@$p);
		}

		# Close all FDs that were passed to the pipe segment in the fork above
		foreach my $fh (@{ $fds{$p} }) {
			close($fh);
		}

		delete($fds{$p});

		close($w);
		close($r_prev);

		$r_prev = $r;
		$w_prev = $w;
	}

	close($w_prev) if $w_prev;

	open(STDIN, '<&', $r_prev);

	exec(@{ $pipe[0] });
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
			POSIX::close($_) for 3 .. 25;
		}
		exec @args;
	}

	$SIG{CHLD} = $old_sigchld if defined($old_sigchld);

	return $output;
}

sub popen3
{
	my ($cmd, $stdin, $stdout, $stderr) = @_;

	if (ref($cmd) ne 'ARRAY' && ref($cmd) ne 'CODE') {
		throw("popen3: First argument must be an array or code ref.");
	}

	throw('$stdout must be a scalar or glob ref') if defined($stdout) && (!ref($stdout) || (ref($stdout) ne 'SCALAR' && ref($stdout) ne 'GLOB'));
	throw('$stderr must be a scalar or glob ref') if defined($stderr) && (!ref($stderr) || (ref($stderr) ne 'SCALAR' && ref($stderr) ne 'GLOB'));

	# Avoid being interrupted by some other SIGCHLD handler.
	my $old_sigchld;
	if (defined($SIG{CHLD})) {
		$old_sigchld = $SIG{CHLD};
		$SIG{CHLD} = undef;
	}

	if (!defined($stdout)) {
		$stdout = \my $outfoo;
	}
	if (!defined($stderr)) {
		$stderr = \my $errfoo;
	}

	# We don't care what may or may not have been passed to stderr or stdout
	$$stdout = undef if ref($stdout) eq 'SCALAR';
	$$stderr = undef if ref($stderr) eq 'SCALAR';

	pipe(my $in_from_parent, my $to_child);
	pipe(my $out_from_child, my $out_to_parent);
	pipe(my $err_from_child, my $err_to_parent);

	my @leak_fd = grep { defined(eval { fileno($_) }) } @$cmd;
	foreach my $fd (@leak_fd) {
		my $flags = fcntl($fd, F_GETFD, 0) or warn $!;
		fcntl($fd, F_SETFD, $flags & (~FD_CLOEXEC)) or die "Can't set flags: $!\n";
	}

	my @cmd = map { defined(eval { fileno($_) }) ? "/proc/self/fd/" . fileno($_) : $_ } @$cmd;
	#print join(" ", @cmd) . "\n";

	my $pid = fork();
	if (!$pid) {
		close($err_from_child);
		close($out_from_child);
		close($to_child);

		open(STDIN, "<&", $in_from_parent);
		open(STDOUT, ">&", $out_to_parent);
		open(STDERR, ">&", $err_to_parent);

		$out_to_parent->autoflush(1);
		$err_to_parent->autoflush(1);

		if (ref($cmd) eq 'ARRAY') {
			if (ref($cmd->[0]) eq 'ARRAY') {
				pipeline_exec(@$cmd);
			}
			else {
				exec(@cmd);
			}
		}
		elsif (ref($cmd) eq 'CODE') {
			exit $cmd->();
		}

		exit 0;
	}

	close($in_from_parent);
	close($out_to_parent);
	close($err_to_parent);
	close($_) foreach @leak_fd;

	$to_child->autoflush(1);

	my $s = IO::Select->new;

	$s->add($out_from_child);
	$s->add($err_from_child);

	if (defined($stdin) && $stdin ne '') {
		$s->add($to_child);
	}
	else {
		close($to_child);
		$to_child = undef;
	}

	do {
		IO::Select->select($s, $s, $s, undef);

		my @readers = $s->can_read(0);
		foreach my $fh (@readers) {
			if ($fh == $out_from_child) {
				my $data;

				my $len = sysread($out_from_child, $data, 1048576);
				if ($len) {
					if (ref($stdout) eq 'SCALAR') {
						$$stdout = '' if ! defined($$stdout);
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

				my $len = sysread($err_from_child, $data, 1048576);
				if ($len) {
					if (ref($stderr) eq 'SCALAR') {
						$$stderr = '' if ! defined($$stderr);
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
				elsif ($! != EAGAIN) {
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

	waitpid($pid, 0);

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

=head1 NAME

ZHive::Common - Common store of helpful methods used through perl-ZHive.


=head1 SYNOPSIS

    use ZHive::Common;

    Error("This is an error message.");


=head2 Methods

=over 4

=item Error(I<@txt>);

Prints an error message in the following format:

print STDERR "Error: " . join(' ', @txt) . "\n";


=item my $alpha = itoa26(I<$int>);

Returns a base-26 string given an integer, where 1 = a, .., 26 = z, 27 =
aa, etc. Returns an empty string if a number less than 1 is passed.


=item my $int = atoi26(I<$alpha>);

Returns a base-10 number given a base-26 string, where a = 1, ..., z =
26, aa = 27, etc.


=item my $gcd = gcd(I<$int1>, I<$int2>);

Returns the greatest common denominator of I<$int1> and I<$int2>.


=item my $lcm = lcm(I<$int1>, I<$int2>);

Returns the least common multiple of I<$int1> and I<$int2>.


=item my $gc_prefix = gc_prefix(I<@strings>);

Takes an array of strings and returns the greatest common prefix. For
example, the greatest common prefix of sda, C<sdb>, and C<sdc> is C<sd>.


=item my $rand = randbytes_base64(I<$bytes>[, I<$eol>]);

Returns base64-encoded random bytes given the number of bytes to retrieve
and optionally an end of line character. See L<MIME::Base64> for the
behavior of $eol.


=item my $hash = read_json(I<$json_file>);

Reads the file I<$conf> returns a hash of its contents. If the file does
not exist or the contents is not valid JSON, read_json() will throw.


=item my $fh = pipeline_exec(I<@cmds>);

Takes an array of commands in the form of array refs and pipes the output
of each command into the input of the subsequent command. Returns the
file handle of the output of the last command run in the sequence. Note
that this will exec(), replacing the running process, so fork() before
you use it.

Example:

  pipeline_exec([ qw/ls -al/ ], [ qw/grep foo/ ]);

The above will exec `ls -al` and pipe the output to `grep foo`.


=item my $output = popen(I<@cmd>);

Retrieve the output of a command and comma separated list of
arguments. STDERR is not redirected. As with most forking calls, $? can
provide process information.


=item my $output = popen3([ I<@cmd> ], I<$stdin>, I<\$stdout>, I<\$stderr>);

Note that $stdout and $stderr are passed as SCALAR references.

Execute I<@cmd>, send to it $stdin via STDIN, and collect STDOUT and STDERR
to I<$stdout> and I<$stderr> respectively. As a convenience, popen3() returns
STDOUT that was collected from the command even if undef is passed as
I<\$stdout>. Note that any of STDIO variables can be passed as undef. If
I<\$stdout> or \$stderr are filehandles, then the output which I<@cmd> provided
will be written to those file handles. At this time, I<$stdin> does not
support a filehandle as an input. As with most forking calls, $? can
provide process information.

If I<$stdin> is undef or '', then STDIN is closed to the child.

You can pass file handles as arguments to the command they will be leaked
into the child process with the command updated as /proc/self/fd/N .
Note that the leaked file handles will be closed by popen3 so if you
leak a file descriptor you will not be able to use it after calling
popen3. This is for safety to make sure that the read/write side of the
pipe is closed if a pipe is being passed.

=item my $output = popen3([ [ I<@cmd1> ], ... ], I<$stdin>, I<\$stdout>, I<\$stderr>);

Same as above, but if the first argument is an array of arrays, then it
will run the commands as a pipeline using L<pipeline_exec()>.

As above, file handles can be passed as arguments to commands.

Example:

  $output = popen3([ [ 'ls' ], [ 'grep', 'foo' ] ]);

This is effectively the same as

  $output = `ls |grep foo`;


However, popen3 does not invoke the shell and has secure argument passing.

=item my @pids = pid_find(I<$regex>);

Returns a list of process IDs given I<$regex>.

=back
