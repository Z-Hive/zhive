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

package Redmirror::Device::Disk::DM::LVM;

use strict;
use warnings;

use Redmirror::Common qw/popen3/;
use Redmirror::Exception;
use Redmirror::Device::Disk::DM::LVM::LV;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;
use Redmirror::Device::Disk::DM::LVM::LV::Thinpool;

use JSON;

sub lv_list
{
	my ($class, %args) = @_;

	$args{path} //= $args{vg_name};

	my $snap_name = $args{name};
	my $snap_date = $args{date};
	my $snap_tag = $args{tag};
	my $date_min = $args{date_min};
	my $date_max = $args{date_max};

	my @paths;
	if (defined($args{path})) {
		if (! ref($args{path})) {
			push(@paths, $args{path});
		}
		elsif (ref($args{path}) eq 'ARRAY') {
			@paths = @{ $args{path} };
		}
		else {
			throw("Unsupported data type in variable 'path': " . ref($args{path}), data => $args{path});
		}
	}

	delete($args{name});
	delete($args{date});
	delete($args{tag});
	delete($args{date_min});
	delete($args{date_max});
	delete($args{path});

	my $lv_name_regex;
	if (defined($snap_date) || defined($snap_tag) || defined($snap_name)) {
		$snap_date //= qr(\d{4}(-\d{2}){5});
		$snap_tag //= qr([a-zA-Z0-9]+);
		$snap_name //= qr([a-zA-Z0-9.-]+);
		$lv_name_regex = qr(^${snap_date}[^_]*_${snap_tag}_$snap_name$);
	}

	my $lvs_fields = "lv_name,lv_layout,vg_name," . join(",", keys %args);

	my $json = _lvs(defined($lvs_fields) ? ('-o', $lvs_fields) : (),
					@paths);

	my $lv_list = $json->{report}[0]->{lv};

	my @ret;
	foreach my $lv (@$lv_list) {
		my $matched = 1;
		foreach my $key (keys(%args)) {
			if (!defined($lv->{$key})) {
				throw("$key is not defined in the result of the lvs query.");
			}

			if (!ref($args{$key})) {
				if ($args{$key} ne $lv->{$key}) {
					$matched = 0;
					last;
				}
			}
			elsif (ref($args{$key}) eq 'HASH' || ref($args{$key}) eq 'ARRAY') {
				# If an array, convert to a hash.
				if (ref($args{$key}) eq 'ARRAY') {
					$args{$key} = { map { $_ => 1 } @{ $args{$key} } };
				}

				# If the hash does not set the key of $lv true, then it does not match.
				if (! $args{$key}->{$lv->{$key}}) {
					$matched = 0;
					last;
				}
			}
			else {
				throw("Unhandled reference $key=" . ref($args{$key}));
			}
		}

		if (defined($lv_name_regex) && $lv->{lv_name} !~ /$lv_name_regex/) {
			$matched = 0;
		}

		if ($matched) {
			my $lv_date = $lv->{lv_name};
			$lv_date =~ s/(-|_.+)//g;

			if (defined($date_min)) {
				$date_min =~ s/-//g;
				my $lv_date = substr($lv_date, 0, length($date_min));
				if ($lv_date < $date_min) {
					next;
				}
			}
			if (defined($date_max)) {
				$date_max =~ s/-//g;
				my $lv_date = substr($lv_date, 0, length($date_max));
				if ($lv_date > $date_max) {
					next;
				}
			}

			my $class = detect_class($lv);
			push(@ret, $class->new(name => $lv->{lv_name}, vg => $lv->{vg_name}));
		}
	}

	@ret = sort { $a->{name} cmp $b->{name} } @ret;

	if (wantarray) {
		return @ret;
	}
	elsif (@ret > 1) {
		throw("!wantarray but more than 1 return matched.");
	}

	return $ret[0];
}

sub detect_class
{
	my $path = shift;

	my $lv;
	if (ref($path) eq 'HASH') {
		$lv = $path;
	}
	else {
		my $json;

		$json = _lvs('-o', 'lv_name,lv_layout,vg_name', $path);
		$lv = $json->{report}[0]->{lv}[0];
	}

	if (!defined($lv)) {
		throw("Could not find LV for $path.");
	}

	my $layout = $lv->{lv_layout};

	my $class;
	$class = 'Redmirror::Device::Disk::DM::LVM::LV' if defined($lv);
	$class = 'Redmirror::Device::Disk::DM::LVM::LV::Thin' if (defined($layout) && $layout eq 'thin,sparse');
	$class = 'Redmirror::Device::Disk::DM::LVM::LV::Thinpool' if (defined($layout) && $layout eq 'thin,pool');

	return $class;
}

sub _lvs
{
	my @args = @_;

	my ($json, $err);
	popen3([ qw/lvs --reportformat json/, @args ],
			undef, \$json, \$err);
	if ($? >> 8) {
		throw("lvs returned error: $err", data => \@args);
	}

	my $json_out;

	try {
		$json_out = from_json($json);
	};
	catch {
		throw("Invalid JSON from lvs: $json: $@", data => \@args);
	};

	return $json_out;
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM - Manage LVM logical volumes


=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM;

    $lv = Redmirror::Device::Disk::DM::LVM::detect_class($path);


=head2 Methods

=over 4

=item my @lvs = Redmirror::Device::Disk::DM::LVM->lv_list(%opts);

Returns a list of LV objects given search parameters. Allowed arguments are:

=over 4

=item path => I<$path>|I<@paths>

Path or array ref of paths to get from lvs. The format for 'path' is
[/dev/]vg_name[/lv_name].

=item vg_name => I<$vg_name>|I<@vg_names>

This option is identical to path. Note that if you define both 'vg_name'
and 'path', 'vg_name' will be ignored.

=item name => I<name>

Name of snapshots.

=item date => I<date>

Date of snapshots.

=item date_min => I<date>

Minimum date of snapshots to be returned.

=item date_max => I<date>

Maximum date of snapshots to be returned.

All I<date> values are in the format C<YYYY-mm-dd-HH-MM-SS>.
Substrings reduced from the right-hand side work as well (e.g. YYYY-mm-dd).

=item tag => I<tag>

Tag of snapshots.

=item I<filter> => I<value>

You may also pass I<filter>s that must match the output of a field from
lvs -o lv_all. I<value> can also be in the form of an hashref
( I<filter> => { I<value1> => 1, I<value2> => 1 } ) or an array 
( I<filter> => [ I<value1>, <value2> ] ).

For I<filter> options, see --options in L<lvs(8)>.

=back

=item my $class = Redmirror::Device::Disk::DM::LVM::detect_class($path);

Returns the class of the logical volume $path.

Currently supported classes are:

=over 4

=item L<Redmirror::Device::Disk::DM::LVM::LV>

=item L<Redmirror::Device::Disk::DM::LVM::LV::Thin>

=item L<Redmirror::Device::Disk::DM::LVM::LV::Thinpool>

=back

=back
