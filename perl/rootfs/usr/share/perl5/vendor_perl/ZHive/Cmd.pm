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
