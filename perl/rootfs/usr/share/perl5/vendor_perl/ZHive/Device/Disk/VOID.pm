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

package ZHive::Device::Disk::VOID;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

our $AUTOLOAD;

sub new
{
	my ($class, %args) = @_;

	if (! $args{path}) {
		throw("Cannot create a ZHive::Device::Disk::VOID object without a path");
	}

	if ($args{path} =~ m!^/dev/(dm-\d+|mapper/)!) {
		return ZHive::Device::Disk->detect(%args);
	}

	return $class->SUPER::new(%args);
}

sub get_name
{
	my $self = shift;

	return $self->SUPER::get_name();
}

sub get_path
{
	my $self = shift;

	return $self->SUPER::get_path();
}

sub getsz
{
	my $self = shift;

	return $self->SUPER::getsz();
}

sub getsize64
{
	my $self = shift;

	return $self->SUPER::getsize64();
}

sub AUTOLOAD
{
	my ($self, @args) =@_;

	my $function = $AUTOLOAD;
	$function =~ s/.*:://;

	my $obj = ZHive::Device::Disk->detect(path => $self->get_path());

	bless($self, ref($obj));
	foreach my $key (keys(%$self)) {
		delete($self->{$key});
	}

	foreach my $key (keys(%$obj)) {
		$self->{$key} = $obj->{$key};
	}

	return $self->$function(@args);
}

sub DESTROY {}

1;
__END__

=head1 NAME

ZHive::Device::Disk::VOID - Manage generic functions for a
  ZHive::Device::Disk::* disk object.

=head1 SYNOPSIS

    use ZHive::Device::Disk::VOID;

    $disk = ZHive::Device::Disk::VOID->new(path => '/path/to/disk');
    $disk->getsize64();

=head2 Parent

L<ZHive::Device::Disk>

=head2 Methods

These functions are overloaded because they do not require the actual
class to use. Ssee L<ZHive::Device::Disk> for function details:

=over 4

=item my $name = $self->get_name();

=item my $path = $self->get_path();

=item my $size = $self->getsz();

=item my $size = $self->getsize64();

=back

This function handles everything else:

=over 4

=item AUTOLOAD();

If the function being called is not one of the functions above, AUTOLOAD()
will be hit instead. This function calls ZHive::Device::Disk->detect(path
=> $self->get_path()) and then calls the function with the true class
of disk object. It also replaces $self with that object.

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
