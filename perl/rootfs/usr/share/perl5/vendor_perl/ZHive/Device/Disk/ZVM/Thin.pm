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

package ZHive::Device::Disk::ZVM::Thin;
use parent 'ZHive::Device::Disk::DM::thin';

use strict;
use warnings;

use DBI;

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;
use ZHive::Device::Disk;
use ZHive::Device::Disk::ZVM;

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name		=> 'name_t',
		pool_vol    => 'ZHive::Device::Disk::ZVM::ThinPool'
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		name		=> 'name_t',
		size		=> 'int_t',
		pool_vol	=> 'ZHive::Device::Disk::ZVM::ThinPool'
	};
}


################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (defined($args{path})) {
		$args{name} = $args{path};
		 $args{name} =~ s!^.+/!!g;
	}

	if (! defined($args{name})) {
		throw("You must specify a path or name.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($args{name});

	if (! keys(%$device)) {
		throw("Cannot find ZVM thin device $args{name}");
	}

	my $dm_target_id = $device->{segments}[0]->{dm_target_id};
	if ($dm_target_id != $zvm->get_dm_target_id('thin')) {
		throw("$args{name} is not a ZHive::Device::Disk::ZVM::Thin object.");
	}

	$args{size} = $device->{size};
	$args{pool_vol} = $device->{segments}[0]->{args}[0];
	$args{dev_id} = $device->{segments}[0]->{args}[1];

	return $class->SUPER::new(%args);
}

sub activate
{
	my $self = shift;

	return 1 if $self->is_active();

	$self->SUPER::activate();

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($self->get_name());
	$device->{activate} = 1;

	return $zvm->update_device($device);
}

sub deactivate
{
	my $self = shift;

	return 1 if ! $self->is_active();

	$self->SUPER::deactivate();

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($self->get_name());
	$device->{activate} = 0;

	return $zvm->update_device($device);
}

sub resize
{
	my ($self, $raw_size) = @_;

	if (! defined($raw_size)) {
		$self->throw("Missing required argument 'size'.");
	}

	my ($modifier, $size, $unit);
	if ($raw_size =~ m!^([\+-])?(\d+)([bBsSkKmMgGtTpPeE])?$!) {
		$modifier = $1;
		$size = $2;
		$unit = $3;
	}
	$unit //= 'b';

	$size = convert_to_bytes($size, $unit);

	if ($size % 512 != 0) {
		$self->throw("Size must be a multiple of 512.");
	}

	my $current_size = $self->get_size();

	if (defined($modifier)) {
		if ($modifier eq '+') {
			$size += $current_size;
		}
		elsif ($modifier eq '-') {
			$size = $current_size - $size;
		}
		else {
			$self->throw("Unknown size modified '$modifier'.");
		}
	}

	if ($size == $current_size) {
		return 1;
	}

	my $is_active = $self->is_active();
	my $shrink = 0;

	if ($size < $current_size) {
		$shrink = 1;
	}

	if (! $is_active && $shrink) {
		$self->throw("$self->{name} must be active in order to shrink it.");
	}

	my $zvm = ZHive::Device::Disk::ZVM->new();

	my $device = $zvm->get_device($self->get_name());
	$device->{size} = $size;
	$device->{segments}[0]->{sector_end} = $size >> 9;

	# Only commit if the volume is successfully resized
	$zvm->begin();

	$zvm->update_device($device);
	
	if ($is_active) {
		if ($shrink) {
			$self->discard($size);
		}

		$self->SUPER::resize($size);
	}

	$zvm->commit();

	$self->{size} = $size;

	return 1;
}

sub rename
{
	my ($self, %args) = @_;

	my $orig_name = $self->get_name();
	my $new_name = $args{name};
	if (!defined($new_name)) {
		$new_name = ZHive::Device::Disk::_snapshot_name(name => $orig_name, %args);
	}
	elsif (defined($args{tag}) || defined($args{date})) {
		$self->throw("You cannot pass a name with a date and tag since name overrides the name.");
	}

	$self->SUPER::rename($new_name);

	my $zvm = ZHive::Device::Disk::ZVM->new();
	my $device = $zvm->get_device($orig_name);
	$device->{name} = $new_name;

	return $zvm->update_device($device);
}

sub snapshot
{
	my ($self, %args) = @_;

	my $pool = $self->get_pool();
	return $pool->lvsnapshot(%args, origin => $self);
}

sub delete
{
	my $self = shift;

	$self->deactivate();

	my $pool = $self->get_pool();
	if (! $pool->is_active()) {
		$self->throw("Cannot delete $self->{name} when the pool is inactive!");
	}

	$pool->delete_thin($self->get_dev_id());

	my $zvm = ZHive::Device::Disk::ZVM->new();
	$zvm->delete_device($self->get_name);

	delete($self->{$_}) foreach keys %$self;
	bless($self, 'ZVM_DELETED_OBJECT');

	return 1;
}

sub get_dev_id
{
	my $self = shift;

	try {
		$self->{dev_id} = $self->SUPER::get_dev_id();
	};
	catch {
		my $zvm = ZHive::Device::Disk::ZVM->new();
		my $device = $zvm->get_device($self->get_name());

		$self->{dev_id} = $device->{segments}[0]->{args}[1];
	};

	return $self->{dev_id};
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::ZVM::Thin - Manage device mapper thin objects.


=head1 SYNOPSIS

    use ZHive::Device::Disk::ZVM::Thin;


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=back

See L<ZHive::Device::Disk::DM> for more available methods
