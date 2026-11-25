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

package ZHive::API;
use parent 'ZHive::Object';

use strict;
use warnings;

# You must use any package that is instantiated by the API.
use ZHive::Exception;

our $AUTOLOAD;

sub new
{
	my $class = shift;
	my @args = @_;

	if (ref($class)) {
		$AUTOLOAD = "new";
		return $class->AUTOLOAD(@args);
	}

	return $class->SUPER::new(@args);
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		_obj	=> 'zhive_t',
	};
}

# Returns true if $_[0] can (may) deserialize.
sub _can_deserialize
{
	my $self = shift;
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

	$self->throw("$class cannot deserialize");
}

sub api_wrap_obj
{
	my $self = shift;
	my $obj = shift;

	my $api = ref($self)->new(%$self);
	$api->api_set_obj($obj);

	return $api;
}

sub api_set_obj
{
	my $self = shift;
	$self->{_obj} = shift;

	return $self;
}

sub api_obj
{
	my $self = shift;

	return $self->{_obj};
}

sub _deserialize
{
	require JSON;

	my $self = shift;
	my $json = shift;

	my $h;
	undef $@;

	try {
		$h = JSON::from_json($json);
	};
	catch {
		$self->throw("API client-side exception deserializing JSON: $json");
	};

	# Throw the server-side exception, if any:
	my $e = $self->_get_result_exception($h);
	$e->throw() if $e;

	# Update our local object if the remote object was modified
	if (defined($h->{obj})) {
		my $obj = $self->_instantiate_from_deserialized_hash($h->{obj});
		if (ref($obj)) {
			$self->{_obj} = $obj->{_obj};
		}
	}

	my $ret = $self->_instantiate_from_deserialized_hash($h->{retval});

	return @$ret if wantarray;
	return $ret->[0];
}

sub _get_result_exception
{
	my ($self, $result) = @_;

    if (defined($result)) {
        eval {
            my $a = $result->{exception};
        };

        if ($@) {
            print STDERR "API.pm: _get_result_exception: '$result' is not a hash: $@\n";
			ZHive::Exception::backtrace();
        }
    }

	my $e;
	if ($result->{exception}) {
		$e = $self->_instantiate_from_deserialized_hash($result->{exception});
	}

	return $e;
}

sub _get_result_ignored_exception
{
	my ($self, $result) = @_;

	my $e;
	if ($result->{ignored_exception}) {
		$e = $self->_instantiate_from_deserialized_hash($result->{ignored_exception});
	}

	return $e;
}

# See Also ZHive::Object->deserialize()
sub _instantiate_from_deserialized_hash
{
	my $self = shift;
	my $h = shift;

	my $ret;

	if (ref($h) eq 'HASH' && keys(%$h) == 3 && defined($h->{_obj}) && defined($h->{_class})) {
		if (!$self->_can_deserialize($h->{_class})) {
			$self->throw("Deserializing $h->{_class} is not supported. See ZHive::API::_can_serialize");
		}

		my $class = $h->{_class};

		my $h = $self->_instantiate_from_deserialized_hash($h->{_obj});

		# Instantiate the deserialized object
		my $obj = $class->new(%$h);

		# Servers expect fully deserialized objects,
		# whereas, clients expect objects wrapper as an API:
		if (ref($self) =~ /^ZHive::API::Client/ && ref($obj) ne 'ZHive::Exception') {
			# Create the API wrapper object. Note that ref($self) should be a decendant of ZHive::API.
			$ret = ref($self)->new(
				# Copy all public keys from self into the new API object that encapsulates the deserialized object.
				( map { $_ => $self->{$_} } keys ( %{$self->_class_vars_public()} ) ),
			);

			# Assign the encapsulated API object.
			$ret->api_set_obj($obj);
		}
		else {
			$ret = $obj;
		}
	}
	elsif(ref($h) eq 'ARRAY') {
		$ret = [ map { $self->_instantiate_from_deserialized_hash($_) } @$h ];
	}
	elsif(ref($h) eq 'HASH') {
		$ret = { map { $_ => $self->_instantiate_from_deserialized_hash($h->{$_}) } keys %$h };
	}
	else {
		$ret = $h;
	}

	return $ret;
}

sub AUTOLOAD {
	require JSON;

	our $depth;	BEGIN { $depth = 0; }

	$depth++;

	if ($depth > 100) {
		print STDERR "FATAL: Deep recursion calling $AUTOLOAD via AUTOLOAD.\n";
		exit 1;
	}

	my @ret = _autoload(@_);

	$depth--;

	return @ret if wantarray;
	return $ret[0];
}

sub _autoload
{
	my $self = shift;

	my $function = $AUTOLOAD;

	$function =~ s/.*:://;

	my $object = $self->{_obj};

	if (!defined($object)) {
		$self->throw("Cannot make API call with an undefined object: Did you forget to call api->api_wrap_obj()?");
	}

	# Call the local function if the class indicated that it is safe to do so.
	if ($object->_api_local()->{$function}) {
		return $object->$function(@_);
	}

	my $json = JSON::to_json(
		{
			object		=> $object,
			function	=> $function,
			args		=> [@_],
		},
		{
			allow_blessed	=> 1,
			convert_blessed	=> 1,
			# Never use pretty! It breaks APIs that expect single-line JSON.
			#pretty			=> 0,
		}
	);

	my $ret = $self->_dispatch($json);

	return $self->_deserialize($ret);
}

sub DESTROY { }

1;
__END__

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
