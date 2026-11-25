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

package ZHive::Common;

use strict;
use warnings;

use ZHive::Exception;

use Fcntl;
use File::Path qw(make_path);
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
	@EXPORT = qw(
		atoi26
		convert_from_bytes
		convert_to_bytes
		convert_to_unit
		Error
		gc_prefix
		getppid_other
		grandchild_wait_exit
		hashdive
		is_filehandle
		itoa26
		host_is_alive
		name_filter
		option_filter
		pid_find
		pipeline_exec
		popen
		popen3
		randbytes_base64
		read_json
		zhive_open
		zhive_write
		zhive_mkdir
	);
	@EXPORT_OK = (@EXPORT);
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub Error
{
	print STDERR "Error: " . join(' ', @_) . "\n";
}

sub is_filehandle
{
	my $fh = shift;

	my $ret = defined(eval { fileno($fh) });
	undef($@);

	return $ret;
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
		else { throw("ZHive::Common::convert_to_bytes: Unsupported unit '$unit'.") }
	};

	return $size * $multiplier;
}

sub convert_to_unit
{
	my ($size, $unit) = @_;

	if (! defined($size)) {
		throw("ZHive::Common::convert_to_unit: Missing size.");
	}

	my $c_unit = $size;
	$c_unit =~ s/[0-9\.]+//g;
	$size =~ s/[a-zA-z]//g;

	# Assume bytes if missing
	if (! defined($c_unit) || $c_unit eq '') {
		$c_unit = 'b';
	}

	# Assume bytes if missing
	 if (! defined($unit) || $unit eq '') {
		 $unit = 'b';
	 }

	if (lc($c_unit) eq lc($unit)) {
		return $size;
	}

	$c_unit //= 'b';
	$size = convert_to_bytes($size, $c_unit);

	my $ret_size;
	switch (lc($unit)) {
		case 'b' { $ret_size = $size }
		case 's' { $ret_size = $size / 512 }
		case 'k' { $ret_size = $size / 1024 }
		case 'm' { $ret_size = $size / 1024 / 1024 }
		case 'g' { $ret_size = $size / 1024 / 1024 / 1024 }
		case 't' { $ret_size = $size / 1024 / 1024 / 1024 / 1024 }
		case 'p' { $ret_size = $size / 1024 / 1024 / 1024 / 1024 / 1024 }
		case 'e' { $ret_size = $size / 1024 / 1024 / 1024 / 1024 / 1024 / 1024 }
		else { throw ("ZHive::Common::convert_to_unit: Unsupported unit $unit.") }
	};

	return $ret_size;
}

sub convert_from_bytes
{
	my $size = shift;

	if (! defined($size)) {
		throw("ZHive::Common::convert_from_bytes: Missing size.");
	}

	if ($size =~ m!^([0-9\.]+)([a-zA-Z]+)$!) {
		if ($2 && lc($2) eq 'b') {
			$size = $1;
		}
		else {
			return $size;
		}
	}

	my @unit = qw(b k m g t p e);
	my $index = 0;

	while ($size >= 1024) {
		$size = $size / 1024;
		$index++;
	}

	$size = sprintf("%.2f$unit[$index]", $size);

	return $size;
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

sub host_is_alive
{
	my $host = shift;

	require Net::Ping;

	my $p = Net::Ping->new();

	if ($p->ping($host, 2)) {
		return 1;
	}

	return 0;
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

sub name_filter
{
	my (%opts) = @_;

	my ($input, $filter, @ret);

	$opts{noun} //= 'input';

	# By default, do not validate filters
	$opts{quiet} //= 0;

	if ($opts{case_sensitive}) {
		$input->{$_} = $_ foreach (@{ $opts{input} });
	}
	else {
		$input->{lc($_)} = $_ foreach (@{ $opts{input} });
	}

	# If all of the filters are negations or if there are no filters, add explicit @all
	if ((scalar(@{ $opts{filter} }) == grep { defined($_) && /^\^/ } @{ $opts{filter} }) || (scalar(@{ $opts{filter} }) == 0)) {
		push(@{ $opts{filter} }, '@all');
	}

	# Expand groups and deduplicate
	$filter->{$_} = 1 foreach (_name_filter($opts{filter}, $opts{groupdir}));
	# Warn if exact match filters do not exist unless quiet is specified.
	if (! $opts{quiet}) {
		foreach my $f (grep { m!^\^?([\w/_.-]+)$! } keys(%$filter)) {
			my $m = $f;
			$m =~ s/^\^//;
			$m = lc($m) if ! $opts{case_sensitive};
			if (! defined($input->{$m})) {
				Warn("No $opts{noun} matched filter $opts{filter_name}=$f.");
			}
		}
	}

	# If the filter contains ^@all, return an empty array
	if ($filter->{'^@all'}) {
		return ();
	}

	# Get regex filters
	my @regex = grep { m!^\^?/.*/i?$! } keys(%$filter);

	if (! $opts{case_sensitive}) {
		$filter = { map { lc($_) => 1 } keys(%$filter) };
	}

	# Apply filters to input
	foreach my $i (keys(%$input)) {
		# Skip input that has a negated filter
		if ($filter->{"^$i"}) {
			next;
		}

		# Run regex through each input
		my $next = 0;
		foreach my $r (@regex) {
			my ($raw_regex, $case_sensitive);
			if ($r =~ m!^\^?/(.*)/(i?)$!) {
				$raw_regex = $1;
				$case_sensitive = defined($2) && $2 eq 'i' ? 0 : 1;
				throw("Empty regex passed: $r") if (-z $raw_regex);
			}

			if ((! $opts{case_sensitive}) || (! $case_sensitive)) {
				$raw_regex = "(?i)$raw_regex";
			}

			# Skip input if it matches a negated regex
			if ($r =~ m!^\^/(.*)/i?$!) {
				if ($i =~ m!$raw_regex!) {
					$next = 1;
					last;
				}
			}
			# Push input to @ret if it matches regex
			elsif ($r =~ m!^/(.*)/i?$!) {
				if ($i =~ m!$raw_regex!) {
					push(@ret, $input->{$i});
					$next = 1;
					last;
				}
			}
		}

		next if $next;

		# Push input if it matches in filter or if @all is specified
		if ($filter->{$i} || $filter->{'@all'}) {
			push(@ret, $input->{$i});
		}
	}

	return @ret;
}

sub _name_filter
{
	my ($group, $groupdir, $_list, $_seen, @_stack) = @_;

	$_list //= {};
	$_seen //= {};

	if (!@_stack) {
		@_stack = ($group);
	}

	my ($in, @temp);
	if (ref($group) eq 'ARRAY') {
		@temp = @{ $group };
	}
	else {
		if (! open($in, '<', "$groupdir/$group")) {
			throw("Group \@$group does not exist.");
		}

		@temp = <$in>;
		close($in);
	}

	foreach my $i (@temp) {
		next unless defined($i);
		chomp($i);
		if ($i =~ m!@! && $i !~ m!^\^?@(\w+)$!) {
			throw("Invalid group name $i (Supports characters [0-9a-zA-Z])");
		}

		# Prevent recursing the same group multiple times
		if ($i ne '@all' && $i =~ m!^\^?@(\w+)$!) {
			my $g = $1;
			if ($_seen->{$g}) {
				push(@_stack, $i);
				throw("Recursive group definition found for $i in \@$group", data => \@_stack);
			}

			$_seen->{$g} = 1;
		}

		# Recurse on groups except for @all
		if ($i ne '@all' && $i =~ m!^@(\w+)$!) {
			_name_filter($1, $groupdir, $_list, $_seen, @_stack, $i);
		}
		# Recurse negated groups except for ^@all and add negated members to the list
		elsif ($i ne '^@all' && $i =~ m!^\^@(\w+)$!) {
			foreach my $m (_name_filter($1, $groupdir, {}, $_seen, @_stack, $i)) {
				# If the group is being negated and it includes a negated member,
				# then treat the member as if it was never part of that group.
				if ($m !~ m!^\^(\w+)$!) {
					$_list->{"^$m"} = 1;
				}
			}
		}
		else {
			$_list->{$i} = 1;
		}
	}

	# Remove members that have a negation
	foreach my $k (grep { m!^\^(\w+)! } keys(%$_list)) {
		my $m = $k;
		$m =~ s/^\^//;
		delete($_list->{$m});
	}

	return grep { $_list->{$_} } keys(%$_list);
}

sub option_filter
{
	my ($opts, @input) = @_;

	my $total_filters = scalar(keys(%$opts));
	my (%filters, @ret);

	foreach my $key (keys(%$opts)) {
		$filters{$key}->{$_} = 1 foreach (name_filter(%{ $opts->{$key} }, filter_name => $key));
	}

	foreach my $i (@input) {
		my $matches = 0;

		foreach my $key (keys(%filters)) {
			if (! exists($i->{$key})) {
				throw("Hash missing filtered key $key for $opts->{$key}->{noun}", data => $i);
			}

			$i->{$key} //= '';
			if ($filters{$key}->{$i->{$key}}) {
				$matches++;
			}
		}

		if ($matches == $total_filters) {
			push(@ret, $i);
		}
	}

	return @ret;
}

sub getppid_other
{
	my $pid = shift;

	return getppid() if (! $pid || $pid == $$);

	my $path = "/proc/$pid/stat";
	if (-e $path) {
		open(my $fh, '<', "/proc/$pid/stat")
			or throw("Failed to open $path");
		my $stat = <$fh>;
		close($fh);
		my @stats = split(' ', $stat);
		return $stats[3];
	}

	return undef;
}

sub pipeline_exec
{
	my @pipe = @_;

	my $p;
	my %fds;
	foreach $p (@pipe) {
		my @fds;
		if (ref($p) eq 'ARRAY') {
			@fds = grep { is_filehandle($_) } @$p;
		}

		$fds{$p} = \@fds;
		foreach my $fd (@fds) {
			my $flags = fcntl($fd, F_GETFD, 0) or warn $!;
			fcntl($fd, F_SETFD, $flags & (~FD_CLOEXEC)) or die "Can't set flags: $!\n";
		}

		if (ref($p) eq 'ARRAY') {
			@$p = map { is_filehandle($_) ? "/proc/self/fd/" . fileno($_) : $_ } @$p;
		}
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
			if (ref($p) eq 'ARRAY') {
				exec_and_exit(@$p);
			}
			elsif (ref($p) eq 'CODE') {
				$p->();
			}
			exit 0;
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

	exec_and_exit(@{ $pipe[0] });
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
		exec_and_exit(@args);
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

	throw('$stdout must be a scalar or glob ref') if defined($stdout) && (!ref($stdout) || (ref($stdout) ne 'SCALAR' && ! is_filehandle($stdout)));
	throw('$stderr must be a scalar or glob ref') if defined($stderr) && (!ref($stderr) || (ref($stderr) ne 'SCALAR' && ! is_filehandle($stderr)));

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

	my @leak_fd = grep { is_filehandle($_) } @$cmd;
	foreach my $fd (@leak_fd) {
		my $flags = fcntl($fd, F_GETFD, 0) or warn $!;
		fcntl($fd, F_SETFD, $flags & (~FD_CLOEXEC)) or die "Can't set flags: $!\n";
	}

	my @cmd = map { is_filehandle($_) ? "/proc/self/fd/" . fileno($_) : $_ } @$cmd;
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
				exec_and_exit(@cmd);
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
					elsif (is_filehandle($stdout)) {
						print $stdout $data;
					}
					else {
						throw("Unknown reference for \$stdout: " . ref($stdout));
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
					elsif (is_filehandle($stderr)) {
						print $stderr $data;
					}
					else {
						throw("Unknown reference for \$stderr: " . ref($stderr));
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

sub zhive_open
{
	my @args = @_;

	my $num_args = scalar(@args);

	my $fh;

	# open() does not support passing an array---arguments need to
	# be passed separately. As such, we need to parse the arguments
	# manually.
	if ($num_args == 1) {
		open($fh, $args[0])
			or throw("Failed to open: $!: " . join(',', @args));
	}
	elsif ($num_args == 2) {
		open($fh, $args[0], $args[1])
			or throw("Failed to open: $!: " . join(',', @args));
	}
	elsif ($num_args == 3) {
		open($fh, $args[0], $args[1], $args[2])
			or throw("Failed to open: $!: " . join(',', @args));
	}
	else {
		throw("Unsupported number of arguments to open() $num_args: " . join(',', @args));
	}
	
	my $user = ZHive::Config->perms->user();
	my ($login,$pass,$uid,$gid) = getpwnam($user)
		or throw("Failed to get $user user stats: $!: " . join(',', @args));

	chown($uid, $gid, $fh)
		or throw("Failed to change ownership to $user: $!: " . join(',', @args));

	return $fh;
}

sub zhive_write
{
	my ($file, $contents) = @_;

	if (-f $file) {
		unlink($file);
	}

	my $fh = zhive_open('>', $file);
	print $fh $contents;
	close($fh);

	return 1;
}

sub zhive_mkdir
{
	my ($dir, $mode) = @_;

	$mode //= 0755;
	my $hash = {
		user => ZHive::Config->perms->user(),
		group => ZHive::Config->perms->group(),
		mode => $mode
	};

	return make_path($dir, $hash);
}

# If you try to exec something that does not exist, then it appears as
# though the function will continue instead of exiting.
sub exec_and_exit
{
	exec(@_);

	exit 1;
}

# OCF scripts invoked by Pacemaker will be killed by Pacemaker with
# a SIGKILL if the scripts exceeds the configured resource timeout. In
# addition to killing the script, Pacemaker also kills all of the children
# invoked by that script. Because it is a kill, the scripts cannot trap
# the signal and clean up; because all of the children are killed as well,
# we cannot simply fork and have the parent wait on the child. In order
# to work around that, we need the child not to have a parent process
# of the OCF script---and the only way to do that is to grandchild the
# process. However, we still want the parent to wait for the grandchild
# process to exit so that the OCF script exits when the grandchild is
# done and not before. This is done by leaking the write file descriptor
# from pipe() into the grandchild and then the parent reads the read file
# descriptor, thus blocking until it gets IO or the grandchild exits. Since
# the file descriptor is never written to by the grandchild, the parent
# blocks until the child exits.
sub grandchild_wait_exit
{
	# We use "our" instead of "my" for the write side of the pipe. If
	# we did not, then when the sub exits and $w goes out of scope,
	# the file descriptor will close and the parent will exit.
	pipe(my $r, our $w);

	# Enable leaking the file descriptor into the children
	my $flags = fcntl($w, F_GETFD, 0) or warn $!;
	fcntl($w, F_SETFD, $flags & (~FD_CLOEXEC)) or die "Can't set flags: $!\n";

	# Fork the child
	my $child = fork();
	if ($child) {
		# We are the parent, waitpid for the child and
		# then read to wait for the grandchild's response
		# of the great-grandchild's exit.
		close($w);
		while (waitpid($child, 0) < 0) {}
		my $ggc_exit = <$r>;
		print "ggc: $ggc_exit\n";

		# Try to preserve the signal status from the great-grandchild
		if ($ggc_exit & 0xff) {
			delete($SIG{$_}) foreach keys(%SIG);
			kill($ggc_exit & 0xff, $$);
			exit(($ggc_exit & 0xff) + 128);
		}
		exit($ggc_exit >> 8);
	}

	# Otherwise we are the child, so close the read side of the pipe.
	close($r);

	POSIX::setsid();

	# Fork a grandchild, exit the child.
	if (fork()) {
		exit;
	}

	# Turn off leaking of the file descriptor in the grandchild so
	# that no other process can write to the open file descriptor
	# that would prematurely exit the parent.
	$flags = fcntl($w, F_GETFD, 0) or warn $!;
	fcntl($w, F_SETFD, $flags | FD_CLOEXEC) or die "Can't set flags: $!\n";

	# Launch a great-grandchild and wait on it so that we can report its
	# exit status to the parent.
	my $ggc = fork();
	if ($ggc) {
		while (waitpid($ggc, 0) < 0) {}
		print $w "$?";
		close($w);
		exit($? >> 8);
	}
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


=item my $size = convert_to_bytes(I<$size>, I<$unit>);

Returns the size in bytes given the provide I<$size> and I<$unit>.


=item my $size = convert_to_unit(I<$size>, I<$unit>);

Returns the size in the specified unit. The format of size is
B<float>[bkmgtpe] and the format of unit is [bkmgtpe]. If the unit is not
specified, bytes is assumed.


=item my $size = convert_from_bytes(I<$size>);

Returns the size with attached unit given I<$size> in bytes. As long
as I<$size> is greater than or equal to 1024, size will be converted to
the next highest unit with precision of 2 decimal places. Largest
supported unit is exabyte.

For example, if I<$size> = 46103276, it will return 43.97m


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
example, the greatest common prefix of C<sda>, C<sdb>, and C<sdc> is C<sd>.


=item my $rand = randbytes_base64(I<$bytes>[, I<$eol>]);

Returns base64-encoded random bytes given the number of bytes to retrieve
and optionally an end of line character. See L<MIME::Base64> for the
behavior of $eol.


=item my $bool = host_is_alive(I<$host>);

Returns 1 if the host is pingable, otherwise returns 0.


=item my $hash = read_json(I<$json_file>);

Reads the file I<$json_file> returns a hash of its contents. Throws if
the file does not exist or the contents is not valid JSON.


=item my $value = hashdive(I<$hashref>, I<@keys>);

Decends I<hashref> using the given I<@keys> and returns the result.

For example, if you pass the hashref that contains $h->{foo}->{bar} =
baz and pass the keys ['foo','bar'], it will return baz.


=item my $sysmem = get_sys_mem_kb();

Returns the total system memory in kb.


=item my @list = name_filter(I<%opts>);

Returns a list of names filtered on provided options.

Options:

=over 4

=item B<filter_name> I<name>

The name of what is being filtered.

=item B<input> I<input>

An arrayref of strings to be filtered.

=item B<case_sensitive> I<1>|I<0>

Whether or not to filter with case sensitivity. Defaults to 0.

=item B<validate_filters> I<1>|I<0>

Whether or not to validate that all exact match filters exist in
I<input>. Defaults to 0.

=item B<filter> I<filter>

An array of filters to apply to the input. Supports groups by prepending
'@', negation by prepending '^', and regex by surrounding input with '/'.

=item B<noun> I<noun>

A description of what is being filtered. Defaults to C<input>.

=item B<groupdir> I<groupdir>

The directory where groups are defined for what you are filtering.

=back


=item my @list = option_filter(I<$opts>, I<@input>);

Returns a list of inputs filtered on provided options.

Arguments:

=over 4

=item B<opts> I<opts>

A hashref of option hashes to be passed to name_filter().

=item B<input> I<input>

An array of hashes to be filtered. Each key in the input hashes that
exist in the options hashref will be filtered against. If all keys in
an input match the filters in I<opts>, that input will be pushed onto
the return list.

=back


=item my $ppid = getppid_other(I<$pid>);

Returns the parent PID of I<$pid>. If I<$pid> is not specified, or if
I<$pid> == $$, returns getppid().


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


=item my $fh = zhive_open(I<@args>);

Opens a file with I<@args> being passed to open(), sets ownership to
zhive:zhive, and returns the filehandle.


=item my $ret = zhive_write(I<$file>, I<$contents>);

Writes I<$contents> to I<$file> with zhive:zhive ownership.


=item my $ret = zhive_mkdir(I<$path>[, $mode]);

Creates a directory using File::Path::make_path with the user:group of zhive:zhive.

=over 4

=item B<mode> I<mode>

The mode to use for permissions. Defaults to 0755.

=back


=item exec_and_exit(I<@cmd>);

Execute I<@cmd> and exit. This function ensures the process actually exits
after exec(), even if the exec() fails (which would otherwise cause the
function to continue executing).


=item grandchild_wait_exit();

Fork a grandchild process to avoid being killed by Pacemaker's SIGKILL when
OCF scripts exceed their timeout. The grandchild process is orphaned (not a
child of the OCF script), so Pacemaker cannot kill it. The parent blocks
until the grandchild exits by reading from a leaked pipe file descriptor.
This allows OCF scripts to launch long-running operations that survive
script timeout while still waiting for completion.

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
