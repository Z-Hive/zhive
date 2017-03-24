package Redmirror::API::Client;

use strict;
use warnings;

use Redmirror::Common qw/throw/;
use Redmirror::API::Client::Socket;

# Maybe short circuit and return the object if host is localhost
sub new
{
	my ($class, %args) = @_;

	if (!defined($args{host})) {
		throw("host must be defined.");
	}

	my $api = Redmirror::API::Client::Socket->new(host => $args{host});
	$api->api_set_obj($args{obj}) if defined($args{obj});

	return $api;
}

1;
