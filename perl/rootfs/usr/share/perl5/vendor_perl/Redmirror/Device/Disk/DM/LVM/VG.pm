package Redmirror::Device::Disk::DM::LVM::VG;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Common;

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
	};
}

sub _class_vars_required
{
	return [ qw/name/ ];
}

# Our parent is not Redmirror::Device::Disk so we must define our own:
sub _api_local
{
	return {
		get_name => 1,
		get_path => 1
	};
}

sub get_name
{
	my $self = shift;

	return $self->{name};
}

sub get_path
{
	my $self = shift;

	return "/dev/$self->{name}";
}

sub get_lv_by_name
{
	my $self = shift;
	my $lv_name = shift;

	return undef if not $lv_name;

	my $attr = popen(qw|lvs -o lv_attr --noheadings|, $self->{name} . '/' . $lv_name);
	chomp($attr);

	return undef if ($? >> 8);

	my $size = popen(qw|lvs --units m -o lv_size --noheadings|, $self->{name} . '/' . $lv_name);
	chomp($size);
	$size =~ s/ //g;

	my $lv_class;
	if ($attr =~ m/^\s*V/) {
		$lv_class = 'Redmirror::Device::Disk::DM::LVM::LV::Thin';
	}
	else {
		$lv_class = 'Redmirror::Device::Disk::DM::LVM::LV';
	}

	my $lv = $lv_class->new(name => $lv_name, size => $size, vg => $self);

	return $lv;
}

sub get_extent_size_kb
{
	my $self = shift;

	my %vars = redvars('LOCAL_HV_VG');

	my $err;
	my $ext_size = popen3([ 'vgs', $vars{LOCAL_HV_VG}, qw/-o vg_extent_size --noheading --units k/ ],
		undef,
		undef,
		\$err
	);

	if (($? >> 8) != 0) {
		$self->throw($err);
	}

	chomp($ext_size);
	$ext_size =~ s/\..*$//;
	$ext_size =~ s/^\s+//;

	return $ext_size;
}

1;
__END__

=head1 NAME

Redmirror::Device::Disk::DM::LVM::VG - manage LVM volume group

=head1 SYNOPSIS

    use Redmirror::Device::Disk::DM::LVM::VG;

    $vg = Redmirror::Device::Disk::DM::LVM::VG->new(name => $name);

=head2 Methods

=over 4

=item my $name = $vg->get_name();

Returns the name of $vg

=item my $path = $vg->get_path();

Returns the path of $vg

=item my $lv = $vg->get_lv_by_name($name);

Returns an LV object of the name $name

=item my $ext_size = $vg->get_extent_size_kb();

Returns the extend size in kb

=back
