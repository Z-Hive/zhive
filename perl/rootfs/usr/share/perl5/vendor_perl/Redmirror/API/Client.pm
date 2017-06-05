package Redmirror::API::Client;

use strict;
use warnings;

use Redmirror::Exception;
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
__END__

=head1 NAME

Redmirror::API::Client - API client object used to run methods on an alternate host.


=head1 SYNOPSIS

    use Redmirror::API::Client;

    my $api_obj = Redmirror::API::Client->new(host => $host, obj => $obj);


=head2 Methods

L<Redmirror::API::Client> is a wrapper for objects. See the wrapped
object's perldoc for available methods.
