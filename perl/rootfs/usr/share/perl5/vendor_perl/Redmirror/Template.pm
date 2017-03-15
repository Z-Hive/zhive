package Redmirror::Template;

use strict;
use warnings;

use Redmirror::Common;

use Getopt::Long;

sub parse_template
{
	my $type = shift;
	my $file = shift;
	my %vars = @_;

	chdir "/etc/redmirror/templates/$type";

	$file //= 'default';
	if ($file =~ m!^/! && ! -f "$file") {
		print STDERR "No such template file $file\n";
		return undef;
	}

	if (-d $file) {
		if (-e "$file/default") {
			$file = "$file/default";
		}
		else {
			print STDERR "$file/default does not exist.\n";
			return undef;
		}
	}

	my $fh;
	if (!open($fh, '<', $file)) {
		print STDERR "Failed to open template file $file: $!\n";
		return undef;
	}

	my $ret;
	my $num = 1;
	while (my $line = <$fh>) {
		# Enable the syntax of omitting lines by placing ?{var} at the beginning of the line.
		# If the var is undefined, skip the line.
		if ($line =~ s/^\s*\?{(\w+)}//) {
			next unless defined($vars{$1});
		}

		while ($line =~ /(\$(\w+))/g || $line =~ /(\${(\w+)})/ || $line =~ /(\${(\w+):([^}]+)})/g) {
			my ($exp, $var, $val);
			$exp = $1;
			$var = $2;
			$val = $3;

			if (defined($vars{$var})) {
				$val = $vars{$var};
			}
			else {
				$val = $val;
			}

			if (defined($val)) {
				$line =~ s!\Q$exp\E!$val!;
			}
			else {
				print STDERR "Missing value in $file for variable $exp\n";
				close($fh);
				return undef;
			}
		}
		if ($line =~ /\${?\w+/) {
			print "Malformed expression in $file at line $num:\n$line";
			close($fh);
			return undef;
		}
		$ret .= $line;
		$num++;
	}
	close($fh);

	return $ret;
}

1;
