package Redmirror::Template;

use strict;
use warnings;

use Redmirror::Exception;

sub parse_template
{
	my $type = shift;
	my $file = shift;
	my %vars = @_;

	my $pwd = "/etc/redmirror/templates/$type";
	chdir $pwd;

	$file //= 'default';
	if ($file =~ m!^/! && ! -f "$file") {
		throw("No such template file $file");
	}

	if (-d $file) {
		if (-e "$file/default") {
			$file = "$file/default";
		}
		else {
			throw("$file/default does not exist.");
		}
	}

	my $fh;
	if (!open($fh, '<', $file)) {
		throw("Failed to open template file $pwd/$file: $!");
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
				close($fh);
				throw("Missing value in $file for variable $exp");
			}
		}
		if ($line =~ /\${?\w+/) {
			close($fh);
			throw("Malformed expression in $file at line $num:\n$line");
		}
		$ret .= $line;
		$num++;
	}
	close($fh);

	if (! $ret) {
		throw("XML is empty after parsing!");
	}

	return $ret;
}

1;
__END__
