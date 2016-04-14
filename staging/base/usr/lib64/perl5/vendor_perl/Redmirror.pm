use strict;
use warnings;

package Redmirror;

sub get_types
{
	return {
			int_t			=> qr(^\d+$),
			path_relative_t	=> qr(^(/?[a-zA-Z0-9._-]+)+$),
			path_t			=> qr(^(/[a-zA-Z0-9._-]+)+$),
			name_t			=> qr(^[a-zA-Z0-9_.-]+$)
		 };
}

sub get_var_types
{
	return { };
}

sub new
{
	my $class = shift;
	my %args = @_;
	my $self = \%args; # Use attributes supplied in the first argument hashref
	# require $class;
	bless $self, $class;
	if ($self->sanitize_data()) {
		return $self;
	}
    else {
#        Error("Failed sanatization", $self);
        return undef;
    }
}

sub sanitize_data
{
	my $self = shift;
	my $class = ref($self);

	my $types = $self->get_types();
	my $var_types = $self->get_var_types();

	my $ret = 1;
	foreach my $key(keys %{$self}) {
		my ($expected_type, $type);
		my $data = $self->{$key};

		next if !defined $data;

		$expected_type = $var_types->{$key};
		if (!$expected_type) {
			Error("$class\->$key does not have a defined type.");
			$ret = 0;
			next;
		}
		$type = ref($data);
		if ($type) {
			if ($expected_type ne $type) {
				Error("$class\->$key expects type '$expected_type', but found type '$type'.");
				$ret = 0;
			}
		}
		else {
			if (!defined($types->{ $expected_type })) {
				Error("$class\->$key is defined to use type '$expected_type', which is not a defined type.");
				$ret = 0;
				next;
			}

			if ($data !~ m[$types->{ $expected_type }]) {
				Error("$class\->$key failed sanitization for type '$expected_type'.");
				$ret = 0;
			}
		}
	}

#	if (ref($self) ne 'Redmirror') {
#		return $ret && $self->SUPER::sanitize_data();
#	}

	return $ret;
}

sub Error
{
	print STDERR "Error: " . join(' ', @_) . "\n";
}

1;
