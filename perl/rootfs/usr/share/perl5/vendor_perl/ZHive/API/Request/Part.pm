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

package ZHive::API::Request::Part;
use parent 'ZHive::Object';

use strict;
use warnings;

our $AUTOLOAD;

sub _class_vars
{
	return {
		obj			=> 'zhive_t',
		req			=> 'ZHive::API::Request',
		idx			=> 'int_t',
		ret_obj_idx	=> 'int_t',
		function	=> 'name_t',
		args		=> 'ARRAY',
		request_ref	=> 'HASH',
		req_serial	=> 'int_t'
	};
}

sub new
{
	my ($class, %args) = @_;

	if (ref($class) eq __PACKAGE__) {
		my $part = $class;
		my $class = $part->{obj};
		$part->{obj} = $class->new(%args);
		return $part;
	}
	elsif (ref($class)) {
		throw("You may not call new using an API request.");
	}

	return $class->SUPER::new(%args);
}

sub AUTOLOAD {
	our $depth;	BEGIN { $depth = 0; }

	$depth++;

	if ($depth > 100) {
		print STDERR "FATAL: Deep recursion calling $AUTOLOAD via AUTOLOAD.\n";
		exit 1;
	}

	my $self = shift;

	my $function = $AUTOLOAD;
	$function =~ s/.*:://;

	$self->{function} = $function;
	$self->{args} = \@_;
	my $cloned_part = $self->{req}->add_part($self);

	my $part = ZHive::API::Request::Part->new(
			ret_obj_idx	=> $cloned_part->{idx},
			req			=> $self->{req},
			request_ref	=> $cloned_part,
			req_serial	=> $self->{req}->{req_serial}
		);

	# Delete these once they have been added since we don't need them.
	delete($self->{function});
	delete($self->{args});

	$depth--;

	return $part;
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
