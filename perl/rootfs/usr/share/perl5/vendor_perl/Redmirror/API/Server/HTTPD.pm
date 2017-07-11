# Copyright (C) 2014-2017 eWheeler, Inc. <copyright@o.ewheeler.net>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

#!/usr/bin/perl

# This class instantiates HTTP::Daemon->new() from its local Package call to $class->new()
# but encapsulates the HTTP::Daemon object as $self->{_daemon} in a Redmirror::Object class.

package Redmirror::API::Server::HTTPD;
use parent 'Redmirror::API::Server';

use warnings;
use strict;

use Redmirror::Exception;

use HTTP::Daemon;
use HTTP::Response;
use JSON;

sub _class_var_types
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_var_types },
		'HTTP::Daemon' => qr(^HTTP::Daemon$)
	}
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		_daemon => 'HTTP::Daemon'
	};
}

sub run
{
	my $self = shift;
	my %args = @_;

	my $d = $self->{_daemon} = HTTP::Daemon->new(ReuseAddr => 1, %args) || throw($@);

	while (my $c = $d->accept) {
		if (my $req = $c->get_request ) {
			$c->send_response($self->_do_api_call($req));
		}

		$c->close;
		undef $c;
	}
}

1;
__END__
