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

package ZHive::Template;

use strict;
use warnings;

use ZHive::Config;
use ZHive::Exception;

################################################################################
### Class Methods ##############################################################
################################################################################

sub parse_template
{
	my $type = shift;
	my $file = shift;
	my %vars = @_;

	my $pwd = ZHive::Config->paths->templates() . "/$type";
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
		if ($line =~ s/^\s*\?\{([\w\|]+)\}//) {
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

		while ($line =~ /(\$(\w+))/g || $line =~ /(\$\{([\w\|]+)\})/ || $line =~ /(\$\{([\w\|]+):([^}]+)\})/g) {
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
		if ($line =~ /\$\{?\w+/) {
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

ZHive::Template - Manage ZHive templates


=head1 SYNOPSIS

    use ZHive::Template;

    my $xml = ZHive::Template::parse_template(I<$type>, I<$filename>, I<%vars>);


=head2 Parent

None


=head2 Methods

=over 4

=item my $xml = ZHive::Template::parse_template(I<$type>, I<$filename>, I<%vars>);

Parse an XML template and do variable replacement using I<%vars>

Options:

=over 4

=item I<$type>

Type of template. Supported types: devices, drbd and emulators


=item I<$filename>

Name of the template file to use (e.g. disk/scsi-unmap). If you were
to specify only C<disk>, then the default template C<disk/default>
will be used.


=item I<%vars>

Variables within the template to replace. The names and expected values of
the variables depends on which template you use. See /etc/zhive/templates/
to view current templates or to make your own.

=item Template Features

Templates have features that allow for flexibility

Current features:

=over 4

=item Variables

There are a few different formats that variables can take, but the
most basic format is I<$var> and I<${var}>. See below for more advanced
formats.


=item Variable Defaults

If you want a variable to have a default value so one doesn't always need
to be specified, you can do so like this: ${var:0}. In this example,
the variable C<var> can be optionally specified, or a default value of
0 will be used.


=item Multiple Variable Names

If you wish to allow for multiple variable names to be specified for
a particular value, you can do so like this: ${var1|var2}. In this
example, you can either specify I<var1> or I<var2> to issue a variable
replacement. If, however, you specify both I<var1> and I<var2> at the
same time, the parse will fail. Note that if you name your alternate
variables arg#, where # is a sequence starting at 0, you can ommit
the variable names when using commandline tools that parse templates
(e.g. L<vm-attach(8)>). If you do this, you must specify the variables
in the correct order.


=item Optional Variables

If a line in your template should only exist if a specific variable is
specified, then you can do the following:

?{var}  <foo bar="$var"/>

In the above example, the entire line will be omitted unless I<var>
was passed.

=back

=back


=item my $vars = parse_type_options(I<$string>);

Parses a string in the format of foo:var1=val1[,var2=val2[,...]] and
stores the results in a hash ({ type => 'foo', var1 => 'val1', var2 =>
'val2' }). Returns a hashref.

Values supplied without a variable name are assigned to I<arg0>, I<arg1>,
etc. in order:

  foo:val0,var1=val1,val2  =>  { type=>'foo', arg0=>'val0',
                                 var1=>'val1', arg1=>'val2' }


=item my $vars = parse_options(I<$string>);

Parses a string in the format var1=val1[,var2=val2[,...]] and stores
the results in a hash ({ var1 => 'val1', var2 => 'val2' }). Returns a
hashref.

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
