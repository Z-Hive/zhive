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

package ZHive::Device::Disk::DM::Thin;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

no warnings 'redefine';

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name		=> 'name_t',
		size		=> 'int_t',
		pool_vol	=> 'zhive_disk_t',
		dev_id		=> 'int_t'
	};
}

sub _class_vars_required
{
	return [ qw/name size dev_id/ ];
}

sub new
{
	my ($class, %args) = @_;

	if (defined($args{name}) && ! defined($args{size})) {
		my @table = ZHive::Device::Disk::DM::dm_table($args{name});
		if ($table[0]->[2] ne 'thin') {
			throw("$args{name} is not a thin object (" . $table[0]->[2] . ")");
		}

		$args{size}     = $table[0]->[1] << 9;
		$args{dev_id}   = $table[0]->[4];
	}

	return $class->SUPER::new(%args);
}

sub activate
{
	my $self = shift;

	return 1 if $self->is_active();

	my $pool = $self->get_pool();

	return ZHive::Device::Disk::DM::dm_create($self->get_dm_name(),
		[ 0, $self->get_size() >> 9,
		'thin', $pool->get_path(), $self->get_dev_id() ]);
}

sub create
{
	my $self = shift;

	return $self->activate();
}

sub deactivate
{
	my $self = shift;

	return 1 if ! $self->is_active();

	return $self->dm_remove();
}

sub resize
{
	my ($self, $size) = @_;

	my $pool = $self->get_pool();
	$self->dm_reload(0, $size >> 9,
		join(' ', 'thin', $pool->get_path(), $self->get_dev_id()));

	$self->{size} = $size;

	return 1;
}

sub get_pool
{
	my $self = shift;

	return $self->{pool_vol};
}

sub get_dev_id
{
	my $self = shift;

	return $self->{dev_id} if defined($self->{dev_id});

	if (! $self->is_active()) {
		$self->throw("Cannot get id of inactive device");
	}

	my @table = $self->dm_table();

	return $self->{dev_id} = $table[4];
}

sub get_size
{
	my $self = shift;

	return $self->{size};
}

sub discard
{
	my ($self, $offset) = @_;
	$offset //= 0;

	my ($out, $err);
	popen3([ qw/blkdiscard --offset/, $offset, $self->get_path() ],
		undef, \$out, \$err);
	if (($? >> 8) != 0) {
		$out //= '';
		$err //= '';
		$self->throw("Failed to discard $self->{name}: $out $err");
	}

	return 1;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM::Thin - Manage DM thin


=head1 SYNOPSIS

    use ZHive::Device::Disk::DM::Thin;

    $thin = ZHive::Device::Disk::DM::Thin->new(name => I<$name>);
    $thin->activate();


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item $thin->activate();

Activate $thin


=item $thin->create();

Same as $thin->activate();


=item $thin->deactivate();

Deactivate $thin


=item $thin->resize(I<$size>);

Resize $thin


=item my $pool = $thin->get_pool();

Returns the pool as a L<ZHive::Device::Disk::DM::Thinpool> object


=item my $dev_id = $thin->get_dev_id();

Returns the device ID for $thin


=item my $size = $thin->get_size();

Returns the size of $thin


=item $thin->discard(I<$offset>);

Runs a blkdiscard on $thin starting at I<$offset>. Defaults to discarding
the entire disk.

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
