use strict;
use warnings;

=head1 VG.pm
=cut

package Redmirror::Device::Disk::DM::LVM::VG;
use parent 'Redmirror::Object';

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

sub get_name
{
	my $self = shift;

	return $self->{name};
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

sub get_lvs_by_regex
{
	my $self = shift;
	my $regex = shift;

	my $lvs = popen('lvs -o lv_name ' . $self->{name} . " |grep -P '$regex'");
	chomp($lvs);

	my @vols;
	foreach my $lv (split /\n/, $lvs) {
		$lv =~ s/ //g;
		push @vols, $self->get_lv_by_name($lv);
	}

	return @vols;
}

1;