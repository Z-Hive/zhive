# Copyright (C) 2014-2017 eWheeler, Inc. <copyright@o.ewheeler.net>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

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
		if ($line =~ s/^\s*\?{([\w\|]+)}//) {
			my @keys = split(/\|/, $1);
			my $next = 1;
			foreach my $key (@keys) {
				# If we were passed $key, we do not want to skip the line.
				if (defined($vars{$key})) {
					$next = 0;
					last;
				}
			}
			next if $next;
		}

		while ($line =~ /(\$(\w+))/g || $line =~ /(\${([\w\|]+)})/ || $line =~ /(\${([\w\|]+):([^}]+)})/g) {
			my ($exp, $vars, $default_val, $val, $val_set_by);
			$exp = $1;
			$vars = $2;
			$default_val = $3;

			my @vars = split(/\|/, $vars);
			foreach my $var (@vars) {
				if (defined($vars{$var})) {
					if (defined($val)) {
						throw("Cannot use both '$val_set_by' and '$var' to set a value. Only define one.",
							data => { $val_set_by => $val, $var => $vars{$var} });
					}
					$val = $vars{$var};
					$val_set_by = $var;
				}
			}
			if (!defined($val)) {
				$val = $default_val;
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

sub parse_type_options
{
	my $dev_string = shift;

	return undef unless defined($dev_string);

	my ($vars, $opts_string);

	if ($dev_string !~ m/^([^:]+):?([^:]*)$/) {
		throw("Invalid format ($dev_string)");
	}

	if ($dev_string =~ m/^([^:]+):([^:]+)$/) {
		my $idx = index($dev_string, ':');
		if ($idx < 0) {
			$vars->{type} = $dev_string;
		}
		else {
			$vars->{type} = substr($dev_string, 0, index($dev_string, ':'));
			$opts_string = substr($dev_string, index($dev_string, ':') + 1);
		}
	}
	elsif ($dev_string !~ m/,/) {
		$vars->{type} = $dev_string;
	}
	else {
		$opts_string = $dev_string;
	}

	return parse_options($opts_string, $vars);
}

sub parse_options
{
	my ($opts_string, $vars) = @_;

	return $vars unless defined($opts_string);

	my @opts = split(/,/, $opts_string);

	my $arg_num = 0;
	foreach my $opt (@opts) {
		my ($var, $val) = split(/=/, $opt);
		if (!defined($val)) {
			$val = $var;
			$var = "arg$arg_num";
			$arg_num++;
		}
		if (defined($vars->{$var}) && $vars->{$var} ne $val) {
			throw("'$var' is already assigned as '$vars->{$var}', but trying to assign to '$val'.");
		}
		$vars->{$var} = $val;
	}

	return $vars;
}

1;
__END__

=head1 NAME

Redmirror::Template - Manage Redmirror templates

=head1 SYNOPSIS
