# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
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

################################################################################
### Class Methods ##############################################################
################################################################################

sub lv_list
{
	my ($class, %args) = @_;

	$args{path} //= $args{vg_name};

	my $snap_name = delete($args{name});
	my $snap_date = delete($args{date});
	my $snap_tag = delete($args{tag});
	my $snap_date_min = delete($args{date_min});
	my $snap_date_max = delete($args{date_max});
	my $lvs_select = delete($args{select});
	my $fields = delete($args{fields});
	my $field_data = delete($args{field_data});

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

	delete($args{path});

	my $lvs_fields = "lv_name,lv_layout,vg_name," . join(",", keys(%args));
	my @fields;
	if ($fields) {
		@fields = split(',', $fields);
		$lvs_fields .= ",$fields";
	}

	my $json = _lvs(
					defined($lvs_fields) ? ('--options', $lvs_fields) : (),
					defined($lvs_select) ? ('--select', $lvs_select) : (),
					@paths
				);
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

		if (Redmirror::Device::Disk::_snapshot_name_valid($lv->{lv_name})) {
			my ($date, $tag, $name) = Redmirror::Device::Disk::_snapshot_name_parse($lv->{lv_name});
			$matched = 0 if (defined($snap_date) && !$date->begins_with($snap_date));
			$matched = 0 if (defined($snap_tag) && $snap_tag ne $tag);
			$matched = 0 if (defined($snap_name) && $snap_name ne $name);

			$matched = 0 if (defined($snap_date_min) && $date lt $snap_date_min);
			$matched = 0 if (defined($snap_date_max) && $date gt $snap_date_max);
		}
		elsif ($snap_date // $snap_date_min // $snap_date_max // $snap_tag // $snap_name) {
			$matched = 0;
		}

		if ($matched) {
			my $class = detect_class($lv);
			my %new_args = (name => $lv->{lv_name}, vg => $lv->{vg_name});

			my $obj = $class->new(%new_args);
			push(@ret, $obj);

			if ($field_data) {
				foreach my $field (@fields) {
					$field_data->{$obj}->{$field} = $lv->{$field};
				}
			}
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

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _lvs
{
	require JSON;

	my @args = @_;

	my ($json, $err);
	popen3([ qw/lvs --reportformat json/, @args ],
			undef, \$json, \$err);
	if ($? >> 8) {
		throw("lvs returned error: $err", data => \@args);
	}

	my $json_out;

	try {
		$json_out = JSON::from_json($json);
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

=item fields => I<fields>

Comma separated list of fields to include in the lvs output. For example,
'lv_full_name,data_percent'.

=item field_data => I<\%field_data>

If specified, the passed hashref will be populated with the fields data
from the fields passed by "fields" for each logical volume found. For
example, if you pass fields => data_percent, then field_data will be
populated with $field_data->{I<lv_name>}->{data_percent} for each LV.

=item select => I<expression>

Return logical volumes based on certain parameters. For
example, passing 'lv_layout = pool' will return
L<Redmirror::Device::Disk::DM::LVM::LV::Thinpool> objects only. See
L<lvs(8)> for more information on the 'select' option.

=back

All I<date> values below are L<Redmirror::Date> objects.

=over 4

=item date => I<date>

Date of snapshots.

=item date_min => I<date>

Minimum date of snapshots to be returned.

=item date_max => I<date>

Maximum date of snapshots to be returned.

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
