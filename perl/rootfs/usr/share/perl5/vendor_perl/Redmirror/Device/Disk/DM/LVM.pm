package Redmirror::Device::Disk::DM::LVM;

use strict;
use warnings;

use Redmirror::Common qw/popen3 popen throw/;
use Redmirror::Exception;
use Redmirror::Device::Disk::DM::LVM::LV;
use Redmirror::Device::Disk::DM::LVM::LV::Thin;
use Redmirror::Device::Disk::DM::LVM::LV::Thinpool;

use JSON;

sub lv_list
{
	my ($class, %args) = @_;

	my $snap_name = $args{snap_name};
	my $snap_date = $args{snap_date};
	my $snap_tag = $args{snap_tag};

	my $path = $args{path};
	$path = $path->get_path() if (ref($path));

	delete($args{snap_name});
	delete($args{snap_date});
	delete($args{snap_tag});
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
					defined($path) ? $path : ());

	my $lv_list = $json->{report}[0]->{lv};

	my @ret;
	foreach my $lv (@$lv_list) {
		my $matched = 1;
		foreach my $key (keys(%args)) {
			if (defined($lv->{$key})) {
				if ($args{$key} ne $lv->{$key}) {
					$matched = 0;
					last;
				}
			}
			else {
				throw("$key is not defined in the result of the lvs query.");
			}
		}

		if (defined($lv_name_regex) && $lv->{lv_name} !~ /$lv_name_regex/) {
			$matched = 0;
		}

		if ($matched) {
			my $class = detect_class($lv);
			push @ret, $class->new(name => $lv->{lv_name}, vg => $lv->{vg_name});
		}
	}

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
		throw("lvs returned error: $err", @args);
	}

	my $json_out;

	try {
		$json_out = from_json($json);
	};
	catch {
		throw("Invalid JSON from lvs: $json: $@", @args);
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

=item path => I<path>

Path of a logical volume

=item snap_date => I<date>

Date of a snapshot in the format C<YY-mm-dd-HH-MM-SS>

=item snap_tag => I<tag>

Tag of a snapshot

=item snap_name => I<name>

Name of a snapshot

=back

For additional filter options, see `lvs -o help`

=item my $class = Redmirror::Device::Disk::DM::LVM::detect_class($path);

Returns the class of the logical volume $path. Currently supported classes are Redmirror::Device::Disk::DM::LVM::LV, Redmirror::Device::Disk::DM::LVM::LV::Thin, and Redmirror::Device::Disk::DM::LVM::LV::Thinpool

=back
