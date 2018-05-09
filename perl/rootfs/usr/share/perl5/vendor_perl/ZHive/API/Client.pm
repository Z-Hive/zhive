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

package ZHive::API::Client;

use strict;
use warnings;

use ZHive::Exception;
use ZHive::API::Client::Socket;

# Maybe short circuit and return the object if host is localhost
sub new
{
	my ($class, %args) = @_;

	if (!defined($args{host})) {
		throw(__PACKAGE__ . ": Missing required argument host.");
	}

	my $api = ZHive::API::Client::Socket->new(host => $args{host});
	$api->api_set_obj($args{obj}) if defined($args{obj});

	return $api;
}

1;
__END__

=head1 NAME

ZHive::API::Client - API client object used to run methods on an alternate host.


=head1 SYNOPSIS

    use ZHive::API::Client;

    my $api_obj = ZHive::API::Client->new(host => $host, obj => $obj);


=head2 Methods

L<ZHive::API::Client> is a wrapper for objects. See the wrapped
object's perldoc for available methods.
