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

package ZHive::Device;
use parent 'ZHive::Object::XML';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Exception;
use ZHive::Template;
use ZHive::Device::Disk;
use ZHive::Device::Interface;

################################################################################
### Class Methods ##############################################################
################################################################################

sub from_template
{
	my ($class, %vars) = @_;

	my $xml = ZHive::Template::parse_template('devices', $vars{type}, %vars);

	return ZHive::Device->from_xml($xml);
}

sub from_xml
{
	require XML::Twig;

	my ($class, $xml) = @_;

	my $twig = XML::Twig->new();
	$twig->parse($xml);

	return $class->from_twig($twig->root());
}

# from_twig is used by $vm->find_devices() in order to detect the
# device object from the <device> twig.
sub from_twig
{
	my ($class, $twig) = @_;

	my %class = (
			disk		=> 'ZHive::Device::Disk',
			interface	=> 'ZHive::Device::Interface'
		);

	my $tag = $twig->tag();
	my $root_class = $class{$tag};

	# Default class
	$root_class //= $class;

	my $device = $root_class->detect(twig => $twig);

	return $device;
}

sub load_template
{
	my ($self, %vars) = @_;

	my $xml = ZHive::Template::parse_template('devices', $vars{type}, %vars);

	$self->set_xml($xml);

	return $xml;
}

sub get_vm_name
{
	my $self = shift;

	my $twig = $self->get_twig();

	my $vm_twig = $twig->root();

	if (! defined($vm_twig)) {
		return undef;
	}

	return $vm_twig->first_child_text('name');
}

sub set_boot_order
{
	my ($self, $order) = @_;

	$self->del_boot_order();

	my $twig = $self->get_twig();
	$twig->insert_new_elt('last_child', 'boot', { order => $order });

	return 1;
}

sub del_boot_order
{
	my $self = shift;

	my $twig = $self->get_twig();
	my $boot;
	try {
		my $boot = $twig->first_child('boot');
		$boot->delete();
	};
	catch { undef($@) };

	return 1;
}

################################################################################
### Overloadable Methods #######################################################
################################################################################

sub detect
{
	my ($class, %args) = @_;

	return $class->new(%args);
}

sub pre_attach
{
	my ($self, $vm) = @_;
	return 1;
}

sub post_detach
{
	my ($self, $vm) = @_;
	return 1;
}

1;
__END__

=head1 NAME

ZHive::Device - Manage device objects.


=head1 SYNOPSIS

    use ZHive::Device;

    my $device = ZHive::Device->from_xml($xml);


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $dev = ZHive::Device->detect(I<%vars>);

Detect the ZHive::Device class and returns it. Since this method is
in the base class, it will return a generic ZHive::Device object.


=item my $dev = ZHive::Device->from_template(type => I<$type>, I<%vars>);

Returns a device object of I<$type> from the template variables I<%vars>. See
L<ZHive::Template> for more information.


=item my $dev = ZHive::Device->from_xml(I<$xml>);

Returns a device object from I<$xml>. This method detects the appropriate
child class from the XML and its contents and returns it. For
example, if the XML is of a LVM thin device, it will use the device
path in I<$xml> determine that it is an LVM thin device and return a
L<ZHive::Device::Disk::LVM::LV::Thin> object.


=item my $dev = ZHive::Device->from_twig(I<$twig>);

Returns a device object from I<$twig>. This method detects the appropriate
child class from the I<$twig> and its contents and returns it. For
example, if the I<$twig> is of a LVM thin device, it will use the device
path in I<$twig> determine that it is an LVM thin device and return a
L<ZHive::Device::Disk::LVM::LV::Thin> object.


=item $dev->load_template(I<%vars>);

Load an XML template for $dev. See L<ZHive::Template> for more
information.


=item my $vm_name = $dev->get_vm_name();

Get the name of the VM that $dev is attached to. This method only works
if $dev was retrieved from $vm->find_devices().


=item $dev->set_boot_order(I<$order>);

Set the boot order to I<$order> for $dev.


=item $dev->del_boot_order();

Clear the boot order for $dev.


=item $dev->pre_attach();

Some Devices have pre_attach methods. Not all devices need it, so we
create a stump method in the base class that does nothing.


=item $dev->post_detach();

Some Devices have post_detach methods. Not all devices need it, so we
create a stump method in the base class that does nothing.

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
