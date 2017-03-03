package Redmirror::API::Server;
use parent 'Redmirror::API';

use warnings;
use strict;

use JSON;

sub _do_api_call
{
	my $self = shift;
	my $json = shift;

	#Debug('request: ', $json);

	my $h = from_json($json);
	my $object = $self->_instantiate_from_deserialized_hash($h->{object});
	my $function = $h->{function};
	my $args = $self->_instantiate_from_deserialized_hash($h->{args});

	### Execute the request (RPC call):
	#Debug(ref($object). "->$function(args):", @$args);


	my $return;
	undef $@;
	eval {
		$return = [ $object->$function(@$args) ];
#		$self->throw('some exception');
	};
	my $exception = $@;
	#Debug($exception);
	### Build and return response
	my $resp = to_json( {
			exception	=> $exception,
			retval		=> $return
		},
		{
			convert_blessed => 1
		}
	);

	#Debug 'response: ', $resp;

	return $resp;
}

1
