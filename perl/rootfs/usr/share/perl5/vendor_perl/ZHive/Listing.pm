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

package ZHive::Listing;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Exception;

use overload
	'""' => 'stringify';

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
		structure => 'HASH'
	};
}

sub new
{
	my ($class, %args) = @_;

	if (! $args{structure} || ! $args{structure}->{columns} || ! $args{structure}->{list}) {
		throw("Missing structure or structure elements");
	}

	return $class->SUPER::new(%args);
}

sub stringify
{
	require JSON;

	my $self = shift;

	$self->process();

	return JSON::to_json($self->{_result}->{list}, { pretty => 1, convert_blessed => 1 });
}

sub process
{
	my ($self, %opts) = @_;

	if ($self->{_result} && ! $opts{refresh}) {
		return 1;
	}

	my $columns = $self->{structure}->{columns};
	my $list = $self->{structure}->{list};

	my (@lines, @temp, %hashnames, $heading);

	my $result = {};

	my $order = 1;
	foreach my $h (@$columns) {
		$h->{justify} //= 'right';
		$h->{header_justify} = $h->{header_justify} ? $h->{header_justify} : $h->{justify};

		my $key = lc($h->{text});
		$key =~ s/ ?%/_percent/g;
		$key =~ s/ /_/g;
		$hashnames{$h->{text}} = $key;

		$heading->{$key}->{width} = length($h->{text});
		$heading->{$key}->{text} = $h->{text};
		$heading->{$key}->{order} = $order;
		$heading->{$key}->{justify} = $h->{justify};
		$heading->{$key}->{header_justify} = $h->{header_justify};

		$order++;
	}

	$result->{heading} = $heading;

	foreach my $l (@$list) {
		my $hash = {};
		my $list_item = {};
		foreach my $h (@$columns) {
			my $object = ref($l) eq 'HASH' ? $l->{object} : $l;
			my $value = $h->{value}($object);
			my $key = $hashnames{$h->{text}};
			if (length($value) > $heading->{$key}->{width}) {
				$heading->{$key}->{width} = length($value);
			}

			$hash->{$key} = $value;
		}

		$list_item->{object} = $hash;

		if (ref($l) eq 'HASH' && $l->{items}) {
			foreach my $item (@{ $l->{items} }) {
				my $hash = {};
				foreach my $h (@$columns) {
					my $value = $h->{value}($item);
					my $key = $hashnames{$h->{text}};
					if (length($value . '  ') > $heading->{$key}->{width}) {
						$heading->{$key}->{width} = length($value . '  ');
					}

					$hash->{$key} = $value;
				}

				push(@{ $list_item->{items} }, $hash);
			}
		}

		push(@{ $result->{list} }, $list_item);
	}

	$self->{_result} = $result;

	return 1;
}

sub print
{
	my ($self, %opts) = @_;

	$self->process(%opts);

	my $heading = $self->{_result}->{heading};
	my $list = $self->{_result}->{list};

	my $text;
	if (! $opts{noheading}) {
		$text = _get_line(\%opts, heading => $heading);
	}
	foreach my $l (@$list) {
		$text .= _get_line(\%opts, heading => $heading, hash => $l->{object});

		foreach my $item (@{ $l->{items} }) {
			$text .= _get_line({ sublist => 1 }, heading => $heading, hash => $item);
		}
	}

	print $text;

	return 1;
}

sub _get_line
{
	my @args = @_;

	my $opts = {};
	if (ref($args[0])) {
		$opts = shift(@args);
	}

	$opts->{sublist} //= 0;

	my %args = @args;

	my $heading = $args{heading};
	my $hash = $args{hash};

	my ($format, @columns);
	my $first_column = 1;
	foreach my $key (sort { $heading->{$a}->{order} <=> $heading->{$b}->{order} } keys(%$heading)) {
		if ($opts->{headings} && ! grep(/^$key$/, @{ $opts->{headings} })) {
			next;
		}

		my $buffer = '';
		if ($first_column) {
			if ($opts->{sublist}) {
				$buffer = '  ';
			}
			$first_column = 0;
		}

		if ($format) {
			$format .= '  ';
		}

		$format .= "%";
		my $justify = $hash ? $heading->{$key}->{justify} : $heading->{$key}->{header_justify};
		if (lc($justify) eq 'left') {
			$format .= '-';
		}

		my $column = $hash ? $hash->{$key} : $heading->{$key}->{text};
		$format .= $heading->{$key}->{width} . 's';
		push(@columns, $buffer . $column);
	}
	
	return sprintf("$format\n", @columns);
}

1;
__END__

=head1 NAME

ZHive::Listing - Listing object to list information in an organized way
  given the provided parameters.

=head1 SYNOPSIS

    use ZHive::Listing;

    my $listing = ZHive::Listing->new(%hash);
    $listing->print();

=head2 Parent

L<ZHive::Object>

=head2 Methods

=over 4

=item my $listing = ZHive::Listing->new(structure => I<$hashref>);

Get a new L<ZHive::Listing> object.

Required keys:

=over 4

=item B<columns> I<@array>

An array of columns that defines both the headings and how the values
are generated.

Required keys for B<columns>:

=over 4

=item B<text> I<text>

Column heading

=item B<value> I<sub>

An anonymous sub that will be passed each object in the list to generate
a value.

=back

Optional keys for B<columns>

=over 4

=item B<justify> I<left>|I<right>

How to justify text generated by B<value> in the column. Default is I<right>.

=item B<header_justify> I<left>|I<right>

How to justify the heading of the column. If not specified, B<justify>
will be used.

=back

=item B<list> I<arrayref>

The list of objects you wish to process using B<columns>. You can either
specify an I<arrayref> of the objects themselves, or you can specify an I<arrayref> of hashrefs.

Keys for hashref:

=over 4

=item B<object> I<object>

Required. This is an object you wish to process using B<columns>. If
you do not also specify B<items>, then this optional is equivalent to
specifing an I<arrayref> of objects, rather than an I<arrayref> of {
object => $object }.

=item B<items> I<@arrayref>

Optional. If you want to process additional objects that are a subset
of I<object>, you can list them here.

For example, you can generate B<list> as follows:

  my @list = map { { object => $_, items => [$_->lv_list()] } } $z->get_pools();

Note that the first column of each item in B<items> will be indented 2 spaces.

=back

=back


=item $listing->process(I<%opts>);

Process the data to generate values.

Options:

=over 4

=item B<refresh> I<0>|I<1>

Regenerate the list, refreshing the values. Default is 0.

=back


=item $listing->print(I<%opts>);

Print the table of items.

Options:

=over 4

=item B<refresh> I<0>|I<1>

Regenerate the list, refreshing the values. Default is 0.

=back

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
