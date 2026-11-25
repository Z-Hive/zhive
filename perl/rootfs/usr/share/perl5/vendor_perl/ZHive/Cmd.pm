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

package ZHive::Cmd;

use ZHive::Exception;

use Getopt::Long qw(GetOptionsFromArray);
use Pod::Usage;

use strict;
use warnings;


sub process_command
{
	my ($cmds, $opts, $filter_opts, @args) = @_;

	my $h = $cmds;

	my $args = join(' ', @args);

	my $prev = $h;
	while (@args && ($h = $h->{shift(@args)})) {
		if (ref($h) eq 'HASH' && defined($h->{sub}) && ref($h->{sub}) eq 'CODE') {
			my $help = $h->{help};
			$h->{args} //= 1;

			GetOptionsFromArray(
				\@args,
				%{ $h->{opts} },
				"debug|D"   => sub { $ZHive::Exception::DEBUG++ },
				"help|h"    => sub { help($help); return 1 }
			) or help($help) && return 0;

			# If an option is specified in the hash above, it is automatically created
			# in the hash as undef, but it may be an option from a command that isn't
			# being called. As such, remove all undefined options.
			foreach my $key (keys(%$opts)) {
				if (! defined($opts->{$key}) || (ref($opts->{$key}) eq 'ARRAY' && scalar(@{ $opts->{$key} }) == 0)) {
					delete($opts->{$key});
				}
			}

			foreach my $key (keys(%$filter_opts)) {
				if (! defined($filter_opts->{$key}) || (ref($filter_opts->{$key}) eq 'ARRAY' && scalar(@{ $filter_opts->{$key} }) == 0)) {
					delete($filter_opts->{$key});
				}
			}

			if ($h->{args} && ! @args) {
				help($help);
				return 0;
			}

			return $h->{sub}->(@args);
		}
		$prev = $h;
	}

	if ($prev->{help}) {
		help($prev->{help});
		return 0;
	}

	throw("Unsupported: $args");
}

sub help
{
	my $help = shift;

	if ($help->{section}) {
		pod2usage(-verbose => 99, -sections => $help->{section}, -output => \*STDERR);
		return 1;
	}

	print "Usage:\n";
	foreach my $i (@{ $help->{usage} }) {
		print "    $i\n";
	}

	print "\n";

	print "Arguments:\n";
	foreach my $i (@{ $help->{args} }) {
		print "    $i\n";
	}

	print "\nOptions:\n";

	my @options;

	my $num_req_opts = 0;
	if (defined($help->{options}->{required})) {
		push(@options, @{ $help->{options}->{required} });
		$num_req_opts = scalar(@{ $help->{options}->{required} });
		print  "  Required:\n";
	}

	if (defined($help->{options}->{optional})) {
		push(@options, @{ $help->{options}->{optional} });
	}

	push(@options,
		{
			opt		=> "--help|-h",
			desc	=> "Print this help menu."
		},
		{
			opt		=> "--debug|-D",
			desc	=> "Add additional debugging information for errors."
		}
	);

	my $num = 0;
	foreach my $i (@options) {
		if ($num == $num_req_opts) {
			print "\n  Optional:\n";
		}

		my $tot_len = 32;
		my $opt_len = length($i->{opt}) // 0;
		my $arg_len = length($i->{arg}) // 0;
		if ($opt_len + $arg_len < $tot_len) {
			if ($opt_len >= $arg_len) {
				$opt_len = $tot_len - $arg_len;
			}
			else {
				$arg_len = $tot_len - $opt_len;
			}
		}

		printf("      %-${opt_len}s %${arg_len}s %s\n",
			$i->{opt}, $i->{arg} ? $i->{arg} : "", $i->{desc});

		$num++;
	}

	print "\n";

	if ($help->{options}->{notes}) {
		foreach my $i (@{ $help->{options}->{notes} }) {
			print "    $i\n";
		}
		print "\n";
	}

	return 1;
}

1;
__END__

=head1 NAME

ZHive::Cmd - Command dispatch and help formatting for ZHive CLI tools


=head1 SYNOPSIS

    use ZHive::Cmd;

    ZHive::Cmd::process_command(\%cmds, \%opts, \%filter_opts, @ARGV);


=head2 Methods

=over 4

=item ZHive::Cmd::process_command(I<\%cmds>, I<\%opts>, I<\%filter_opts>, I<@args>);

Walks the command tree I<\%cmds> using the leading elements of I<@args> to select
a sub-command, then calls C<GetOptionsFromArray> to parse any options registered
for that sub-command before invoking its handler.

I<\%opts> and I<\%filter_opts> are shared option-variable hashrefs populated by
C<GetOptionsFromArray>; undefined or empty-array entries are removed before the
handler is called.

Each node in I<\%cmds> is a hashref with the following keys:

=over 4

=item B<sub> I<\&handler>

Required. Coderef invoked with the remaining positional arguments after options
are consumed.

=item B<opts> I<%options>

Options hash passed directly to C<GetOptionsFromArray>. Keys are option
specification strings; values are scalar or array refs into I<\%opts> or
I<\%filter_opts>.

=item B<help> I<\%help>

Help descriptor passed to C<help()> when C<--help|-h> is given or parsing fails.

=item B<args> I<$bool>

If true (the default), the handler requires at least one positional argument.
When no arguments remain after option parsing, C<help()> is printed and 0 is
returned.

=back

Returns the return value of the handler, or 0 on usage error.


=item ZHive::Cmd::help(I<\%help>);

Prints a formatted usage block to STDOUT. I<\%help> is a hashref with the
following keys:

=over 4

=item B<section> I<$section>

If set, delegates to C<pod2usage> with the named POD section name.

=item B<usage> I<\@lines>

List of usage synopsis lines printed under C<Usage:>.

=item B<args> I<\@lines>

List of positional argument descriptions printed under C<Arguments:>.

=item B<options> I<\%opts>

Hashref with optional keys B<required> and B<optional>, each an arrayref of
option descriptors, and B<notes>, an arrayref of free-form note lines printed
after the option table. Each option descriptor is a hashref with keys B<opt>
(the option string), B<arg> (the metavar), and B<desc> (the description).

=back

Returns 1.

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
