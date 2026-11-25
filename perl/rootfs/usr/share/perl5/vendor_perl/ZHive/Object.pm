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

package ZHive::Object;

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Exception;

use overload
	'""' => 'stringify';

# This function is defined by ZHive::Exception because it exports throw.
# It is noted here just for reference, and it does support being called classfully
# from ZHive::Object derived classes.
#  sub throw { }

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub class_var_types
{
	our $types;
	BEGIN {
		my $name_t = "[a-zA-Z0-9_.-]+";
		my $name_spaces_t = "[a-zA-Z0-9 _.-]+";

		$types = {
			int_t					=> qr(^\d+$),
			float_t					=> qr(^\d*\.?\d+$),
			path_relative_t			=> qr(^(/?$name_t)+/?$),
			path_t					=> qr(^(/$name_t)+/?$),
			path_spaces_t				=> qr(^(/$name_spaces_t)+/?$),
			# Do not add pipes in file_mode_t, we don't want someone to allow execution
			file_mode_t				=> qr(^\+?[<>]{1,2}$),
			# url_t from https://mathiasbynens.be/demo/url-regex using @gruber v1
			url_t					=> qr(^\b(([\w-]+://?|www[.])[^\s()<>]+(?:\([\w\d]+\)|([^[:punct:]\s]|/)))$)i,
			name_t					=> qr(^$name_t$),
			vm_name_t				=> qr(^[a-zA-Z]$name_t$),
			size_t					=> qr(^[1-9][0-9.]*[bBsSkKmMgGtTpPeE]$),
			hostname_t				=> qr(^[a-zA-Z][a-zA-Z0-9.-]*$),
			ip4_t					=> qr(^(\d{1,3}\.){3}\d{1,3}(/\d{1,2})?$),
			mac_t					=> qr(^([a-fA-F0-9]{2}:){5}[a-fA-F0-9]{2}$),
			snapshot_date_t			=> qr(^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2}$),
			snapshot_date_partial_t	=> qr(^\d{4}(-\d{2}){0,2}_?(\d{2})?(-\d{2}){0,2}$),
			snapshot_tag_t			=> qr(^[a-zA-Z0-9.-]+$),
			freetext_t				=> qr(^[\r\n\t\x20-\x7E]*$),
			any_t					=> qr(.*), # Only use this if absolutely necessary.

			# ref types
			HASH					=> qr(^HASH$),
			ARRAY					=> qr(^ARRAY$),
			zhive_t					=> qr(^ZHive:?[a-zA-Z:]*$),
			zhive_disk_t			=> qr(^ZHive::Device::Disk:?[a-zA-Z:]*$),

			# Direct class mappings need to be at the end for some strange reason. Don't
			# put anything below this map.
			map { $_ => qr(^$_$) } (
				'ZHive',
				'ZHive::Date',
				'ZHive::Date::Partial',
				'ZHive::Exception',
				'ZHive::API::Request',
				'ZHive::API::Request::Part',
				'ZHive::Device::Disk::LVM::VG',
				'ZHive::Device::Disk::ZVM::ThinPool',
				'XML::Twig::Elt'
			),
		 };
	}

	return $types;
}

sub _class_api_methods
{
	return [];
}

sub _class_vars_serializable
{
	return {};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->_class_vars_serializable() },
	};
}

sub _class_vars_required
{
	return [];
}

sub _class_vars_public
{
	my $self = shift;
	my $vars = $self->_class_vars();

	return {
		map { $_ => $vars->{$_} } grep {!/^_/} keys %$vars,
	};
}

sub _class_vars_default
{
	return {};
}

# Functions mapped as true in this hash will not make remote calls when
# ZHive::API->AUTOLOAD() is called.
sub _api_local
{
	return {};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my $class = shift;
	my %args = @_;
	my $self = \%args; # Use attributes supplied in the first argument hashref
	# require $class;
	bless $self, $class;

	foreach my $arg (keys %args) {
		$self->throw("Private arguments cannot be passed to constructors: $arg") if $arg =~ /^_/;
	}

	my $defaults = $self->_class_vars_default();
	foreach my $default (keys %$defaults) {
		$args{$default} //= $defaults->{$default};
	}

	foreach my $required (@{ $self->_class_vars_required() }) {
		if (not exists($args{$required})) {
			$self->throw("$class-\>new: Required argument '$required' is missing.");
		}
	}
	if ($self->_sanitize_data()) {
		return $self;
	}

	$self->throw("Failed sanatization");
}

# See also ZHive::API->_instantiate_from_deserialized_hash()
sub deserialize
{
	my ($class, $h) = @_;

	my $ret;

	if (ref($h) eq 'HASH' && keys(%$h) == 3 && defined($h->{_obj}) && defined($h->{_class})) {
		if (! can_deserialize($h->{_class})) {
			throw("Deserializing $h->{_class} is not supported. See ZHive::API::_can_serialize");
		}

		my $c = $h->{_class};

		my $h = $class->deserialize($h->{_obj});

		$ret = $c->new(%$h);
	}
	elsif (ref($h) eq 'ARRAY') {
		$ret = [ map { $class->deserialize($_) } @$h ];
	}
	elsif (ref($h) eq 'HASH') {
		$ret = { map { $_ => $class->deserialize($h->{$_}) } keys %$h };
	}
	else {
		$ret = $h;
	}

	return $ret;
}

sub api_obj
{
	my $self = shift;

	$self->throw("Trying to call api_obj on a non-API object.")
}

sub can_deserialize
{
	my $class = shift;

	# ZHive::Pacemaker::CIB must not be serializable because
	# serialization calls dclone which would clone a semaphore,
	# both of which would be up()'ed on destroy. In general,
	# any serialized object must support dclone.
	my $ok = [
		qr/^ZHive::Device::[a-zA-Z:]*$/,
		qr/^ZHive::Exception$/,
		qr/^ZHive::VM(::Snapshot)?$/,
		qr/^ZHive::Date(::Partial)?$/,
		qr/^ZHive$/
	];

	foreach my $regex (@$ok) {
		return 1 if $class =~ $regex;
	}

	throw("$class cannot deserialize");
	
	return 1;
}

################################################################################
### Overloadable Methods #######################################################
################################################################################

sub stringify
{
	require JSON;

	my ($self) = @_;

	# If canonical turns out to be slow, we should find a different
	# solution for when we has on an object.
	return JSON::to_json($self, { convert_blessed => 1, canonical => 1 })
}

sub TO_JSON
{
	my $self = shift;

	# If the object being serialized is an API::Client, then serialize the object instead.
	# This may not be ideal if the serialized object points at a third machine that a second
	# machine is supposed to call from, but hopefully we do not have that issue.
	my $obj = $self;
	$obj = $self->{_obj} if ref($self) =~ /^ZHive::API::Client/;

	# Note that in _obj we require that the key is defined in order to serialize.
	# This may need to be relaxed if a serialized object needs the key to exist
	# but be undefined.
	return { _class => ref($obj),
		_obj => {
			 map { ($_ => $obj->{$_}) }
			 	grep { defined($obj->{$_}) }
					sort(keys(%{ $obj->_class_vars_serializable() }))
		},
		_methods => $obj->_class_api_methods()
	};
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _sanitize_data
{
	my $self = shift;
	my $class = ref($self);

	my $types = $self->class_var_types();
	my $var_types = $self->_class_vars();

	foreach my $key(keys %{$self}) {
		my ($expected_type, $type);
		my $data = $self->{$key};

		next if !defined $data;

		$expected_type = $var_types->{$key};
		if (!$expected_type) {
			$self->throw("$class\->$key does not have a defined type: $key=" . $self->{$key});
		}

		$data = ref($data) if ref($data);

		if (!defined($types->{ $expected_type })) {
			$self->throw("$class\->$key is defined to use type '$expected_type', which is not a defined type.");
		}

		if ($data !~ m[$types->{ $expected_type }]) {
			if ($data =~ m/^ZHive::API::Client/ && ref($self->{$key}->{_obj}) =~ m[$types->{ $expected_type }]) {
				next;
			}
			$self->throw("$class\->$key failed sanitization for type '$expected_type': $data " . $types->{ $expected_type });
		}
	}

	return 1;
}

sub _get_template
{
	my $self = shift;
	my $type = shift;

	my $templates = $self->_class_templates();

	return $templates->{$type};
}

1;
__END__

=head1 NAME

ZHive::Object - Base class for ZHive objects. If an object
has a concept of its own XML, ZHive::Object::XML will be its base
class instead.

=head1 SYNOPSIS

    This class is not intended to be used directly.

=head2 Parent

None

=head2 Methods

=over 4

=item my $obj = $class->new(I<%args>);

Obtain an object of type $class. Arguments to this method depend on the
class of the object.


=item my $obj = $class->deserialize(I<$hash>);

Deserialize a serialized object if it is allowed to be serialized.


=item $class->can_deserialize();

Returns 1 if the class can be deserialized, otherwise returns 0.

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
