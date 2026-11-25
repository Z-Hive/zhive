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

package ZHive::Object::XML;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Exception;

use Storable;

################################################################################
### ZHive Internal Methods #################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars_serializable() },
		xml => 'freetext_t'
	};
}

sub _class_vars
{
	my $self = shift;
	return {
		%{ $self->SUPER::_class_vars() },
		twig => 'XML::Twig::Elt'
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

# If a Twig is passed, then we need to call set_twig in order to keep the Twig
# root to prevent garbage collection. See set_twig for more detail.
sub new
{
	my ($class, %args) = @_;

	my $self = $class->SUPER::new(%args);

	if ($args{twig}) {
		$self->set_twig($args{twig});
	}

	return $self;
}

# get_xml and set_xml will not use twig unless the twig was used earlier
# with either of set_twig or get_twig. Until either of set/get_twig are
# used, the xml remains plain text.
sub get_xml
{
	my $self = shift;

	return $self->{xml} if defined($self->{xml});

	my $twig = $self->get_twig();

	return undef unless defined($twig);
	return $twig->sprint();
}

sub set_xml
{
	my ($self, $xml) = @_;

	delete($self->{twig});
	delete($self->{_twig_root});

	$self->{xml} = $xml;

	# Parse the twig immediately hoping that we can help avoid
	# an interleaved parse/paste bug in Twig::XML.
	# See bug sent on 12/11/17.
	return $self->get_twig();
}

# The "xml" attribute is not deserialized into a Twig, but calling get_twig
# or get_xml will delete the "xml" attribute and replace it with a twig.
# "xml" and "twig" should not be accessed directly.
sub get_twig
{
	require XML::Twig;

	my $self = shift;

	if (defined($self->{twig}) && defined($self->{xml})) {
		$self->throw("Twig and XML are mutually exclusive. This should never happen.");
	}

	if (! defined($self->{twig}) && defined($self->{xml})) {
		my $twig = XML::Twig->new();
		$twig->parse($self->{xml});
		$self->set_twig($twig->root());
		delete($self->{xml});
	}

	return $self->{twig};
}

sub set_twig
{
	my ($self, $twig) = @_;

	delete($self->{xml});

	if (! defined($twig)) {
		delete($self->{twig});
		delete($self->{_twig_root});
		return undef;
	}
	elsif (ref($twig) eq 'XML::Twig::Elt') {
		# Keep a reference to the root. If we don't, then there is a bug on the
		# next XML::Twig->parse($xml) which loses the root.
		$self->{_twig_root} = $twig->root();
		return $self->{twig} = $twig;
	}
	else {
		$self->throw("Unknown class for Twig: " . ref($twig));
	}
}

sub get_dot_hash
{
	my $self = shift;

	my @dots = _hash_to_dots($self->get_hash());

	my %ret;
	foreach my $string (@dots) {
		my ($key, $val) = split(/=/, $string);
		$ret{$key} = $val;
	}

	return \%ret;
}

sub get_hash
{
	my ($self, %maps) = @_;

	my $twig = $self->get_twig();

	my $hash = $self->_get_hash($twig);

	if (keys(%maps)) {
		map_keys($hash, %maps);
	}

	return $hash;
}

sub match_dots
{
	my ($self, @dots) = @_;

	my $dot_hash = $self->get_dot_hash();

	# Make sure each match filter that was passed matches at least one part
	# of this device. This has the convenient side effect of matching the
	# device if no matches were passed in case there is only one device of
	# that type.
	my $match_count = 0;
	foreach my $string (@dots) {
		my ($key, $val) = split(/=/, $string);
		if (!$key) {
			$self->throw("No key=value pair found: $string");
		}
		elsif (!$val) {
			# If there is no $val, then only the value was passed, so set $val.
			$val = $key;

			# If any $hashkey has the value $val, then we have a match.
			foreach my $hashkey (keys %$dot_hash) {
				if ($dot_hash->{$hashkey} eq $val) {
					$match_count++;
					last;
				}
			}
		}
		else { 
			if (defined($dot_hash->{$key}) && $dot_hash->{$key} eq $val) {
				$match_count++;
			}
		}
	}

	if ($match_count == @dots) {
		return 1;
	}

	return 0;
}

sub map_keys
{
	my ($hash, %keys) = @_;

	# We want to call map_key depth-first, so sort by longest number of dots
	# For example: my $count = () = $str =~ /\./g;
	foreach my $key (sort { scalar( () = $b =~ /\./g ) <=> scalar( () = $a =~ /\./g ) } keys(%keys)) {
		my @path = split(/\./, $key);
		map_key($hash, $keys{$key}, @path);
	}

	return $hash;
}

# This function modifies $h in place and returns the result as a convenience
sub map_key
{
	my ($h, $key, @path) = @_;

	my ($key_name, $key_value_name) = split('=', $key);

	my $p = shift(@path);

	# * is used as a placeholder, which is useful when you are keyed
	# on unique names but wish to key deeper past a variable key.
	# This requires a homogeneous structure after the wildcard.
	if ($p eq '*') {
		foreach my $k (keys(%$h)) {
			# Only decend on hashrefs and arrayrefs, because
			# there may be text strings at that level
			if (ref($h->{$k})) {
				map_key($h, $key, $k, @path);
			}
		}
	}
	elsif (! @path) {
		# Convert this to an arrayref so that the array code
		# can do the same thing
		if (ref($h->{$p}) eq 'HASH') {
			$h->{$p} = [$h->{$p}];
		}

		if (ref($h->{$p}) eq 'ARRAY') {
			my $records = $h->{$p};
			$h->{$p} = {};
			foreach my $i (@$records) {
				if (! defined($i->{$key_name})) {
					throw("No such key '$key_name'", data => { key => $key, hash => $h, path => [ $p, @path ] });
				}

				# If the key is being assigned to a specific
				# child, then set it. Note that if there are
				# multiple child keys, then the ones not
				# specified are lost in the assignment.
				if (defined($key_value_name) && length($key_value_name)) {
					$h->{$p}->{$i->{$key_name}} = $i->{$key_value_name};
				}
				else {
					# Use the value of $i->{$key_name} as the key
					# since it is being keyed upon
					$h->{$p}->{$i->{$key_name}} = $i;
				}
			}
		}
	}
	elsif (ref($h) eq 'HASH' && exists($h->{$p})) {
		if (ref($h->{$p}) eq 'ARRAY') {
			foreach my $i (@{ $h->{$p} }) {
				map_key($i, $key, @path);
			}
		}
		else {
			map_key($h->{$p}, $key, @path);
		}
	}
	else {
		# TODO: log debug here, do not throw
		#throw("No such end path '$p'", data => { hash => $h, key => $key, path => [ $p, @path ] });
	}

	return $h;
}

sub set_twig_attr
{
	my ($self, %attrs) = @_;

	foreach my $dotpath (keys %attrs) {
		$self->_set_twig_attr($dotpath, $attrs{$dotpath});
	}
}

sub get_twig_by_path
{
	my ($self, $dotpath, $twig) = @_;
	$twig //= $self->get_twig();

	my @dots = split(/\./, $dotpath);
	my $tag = shift(@dots);
	if (@dots == 0) {
		return $twig;
	}

	my $twig_tag = $twig->tag();
	if ($twig_tag ne $tag) {
		$self->throw("tag mismatch ($twig_tag vs $tag)");
	}

	my @children = $twig->children($dots[0]);
	if (@children > 1) {
		$self->throw("Finding attributes where there are multiple tags with the same name (tag = <$dots[0]>) is not supported.", data => $twig->sprint());
	}
	elsif (@children == 0) {
		$self->throw("Could not find child of <$twig_tag> with tag of <$dots[0]>.", data => $twig->sprint());
	}

	return $self->get_twig_by_path(join('.', @dots), $children[0]);
}

# Given a dotted path to an element, add a twig as the last child to that
# element. For example:
#   Given domain.devices which contains a list of existing elements, add $twig
#   to the end of that list.
sub add_twig_child
{
	my ($self, $dotpath, $twig) = @_;

	my $parent = $self->get_twig_by_path($dotpath);
	return $twig->paste(last_child => $parent);
}

sub get_twig_attr
{
	my ($self, $dotpath) = @_;

	my $twig = $self->_get_twig_by_attr_path($dotpath);
	if (!$twig) {
		return undef;
	}

	my @dots = split(/\./, $dotpath);
	my $attr = pop(@dots);

	return $twig->att($attr);
}

sub del_twig_attr
{
	my ($self, @attrs) = @_;

	foreach my $dotpath (@attrs) {
		$self->_set_twig_attr($dotpath, undef);
	}
}

sub delete_xml
{
	my $self = shift;
	delete($self->{twig});
	delete($self->{_twig_root});
	delete($self->{xml});
}

sub has_twig
{
	my $self = shift;
	return 1 if ($self->{xml} || $self->{twig});
	return 0;
}

# Note that this function modifies the incoming references by deleting the
# duplicate keys. The return value excludes any hashreferences which have
# no keys.
sub hash_dedupe
{
	my @hashes = @_;

	return @hashes if (@hashes == 1);

	my %matches;
	foreach my $hash (@hashes) {
		foreach my $key (keys %$hash) {
			$matches{"$key=$hash->{$key}"}++;
		}
	}

	foreach my $hash (@hashes) {
		foreach my $key (keys %$hash) {
			if ($matches{"$key=$hash->{$key}"} == @hashes) {
				delete($hash->{$key});
			}
		}
	}

	return grep { keys %$_ } @hashes;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub TO_JSON
{
	my $self = shift;

	my $ret;

	# We serialize the Twig by passing the xml. We do not want to mess with the existing
	# twig during serialization, and we cannot dclone a twig. Instead, move the Twig out,
	# dclone, set the XML, and put the Twig back into $self, then return the clone.
	if (defined($self->{twig}) && ! defined($self->{xml})) {
		my $twig = delete($self->{twig});
		my $_twig_root = delete($self->{_twig_root});

		$ret = Storable::dclone($self);
		my $xml = $twig->sprint();
		$ret->{xml} = $xml if (defined($xml));

		$self->{twig} = $twig;
		$self->{_twig_root} = $_twig_root;
	}
	else {
		$ret = $self;
	}

	return $ret->SUPER::TO_JSON();
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _get_hash
{
	my ($self, @twigs) = @_;

	my %ret;

	if (! @twigs) {
		$self->throw("_get_hash cannot be called without children, this is a bug.");
	}

	foreach my $twig (@twigs) {
		my $entry;

		my $tag = $twig->tag();

		if ($tag eq '#PCDATA') {
			if (defined($ret{$tag})) {
				$self->throw("Multiple children with the same tag having content text is unsupported: tag = $tag", data => $twig->root()->sprint());
			}
			$ret{$tag} = $twig->text();
			next;
		}

		my @children = $twig->children();
		if (@children) {
			$entry = $self->_get_hash(@children);
		}

		my $atts = $twig->atts() // {};
		foreach my $att (keys %$atts) {
			if (! defined($entry->{$att})) {
				$entry->{$att} = $atts->{$att};
			}
			else {
				$entry->{$att}{'#PARENT_ATTR'} = $atts->{$att};
			}
		}

		# If there are multiple entries with the same tag, convert the existing
		# entry into an array and push $entry.
		if (defined($ret{$tag})) {
			if (ref($ret{$tag}) eq 'HASH') {
				$ret{$tag} = [ $ret{$tag}, $entry ];
			}
			elsif (ref($ret{$tag}) eq 'ARRAY') {
				push(@{ $ret{$tag} }, $entry);
			}
			else {
				$self->throw("BUG: Unsupported reference type for existing tag $tag: ref=" . ref($ret{$tag}));
			}
		}
		else {
			$ret{$tag} = $entry;
		}

		# Standalone tags with no attributes nor content nor children are ignored.
		# If we wish to change this behavior,  then somehow it needs to be defined.
		#$ret{$tag} //= undef;
	}

	return \%ret;
}

sub _set_twig_attr
{
	my ($self, $dotpath, $value) = @_;

	my $twig = $self->_get_twig_by_attr_path($dotpath);

	my @dots = split(/\./, $dotpath);

	my $attr = pop(@dots);

	if (defined($value)) {
		if ($attr eq '#PCDATA') {
			$twig->set_text($value);
		}
		else {
			$twig->set_att($attr, $value);
		}
	}
	else {
		$twig->del_att($attr);
	}
}

# Given a dotted path to an attribute, return the child-most twig. For example:
#   disk.address.bus returns the twig for the <address> element
sub _get_twig_by_attr_path
{
	my ($self, $dotpath) = @_;

	my @dots = split(/\./, $dotpath);
	pop(@dots);

	return $self->get_twig_by_path(join('.', @dots));
}

# Convert data structures like:
# { foo => { bar => [ "baz", { zot => "boom" } ] } }
# into:
# foo.bar.0=baz
# foo.bar.1.zot=boom
sub _hash_to_dots
{
	my $h = shift;

	if (!ref($h)) {
		$h //= '(undef)';
		return "=$h";
	}

	my @ret;
	if (ref($h) eq 'HASH') {
		foreach my $key (keys %$h) {
			push @ret, "$key.$_" foreach (_hash_to_dots($h->{$key}));
		}
	}
	if (ref($h) eq 'ARRAY') {
		my $key = 0;
		foreach (@$h) {
			push @ret, $key . ".$_" foreach (_hash_to_dots($h->[$key]));
			$key++;
		}
	}

	s/\.=/=/ foreach @ret;
	s/\.#PARENT_ATTR=/=/ foreach @ret;

	return @ret;
}

1;
__END__

=head1 NAME

ZHive::Object::XML - Manage objects that use XML


=head1 SYNOPSIS

    use ZHive::Object::XML;

    my $obj = ZHive::Object::XML->new(xml => $xml);


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item my $xml = $obj->get_xml();

Returns $obj->{xml} if it exists, otherwise derives the XML from
$obj->{twig}.


=item $obj->set_xml(I<$xml>);

Update $obj->{xml} using I<$xml>. This will unset $obj->{twig} so that
the next time get_twig is called it uses $obj->{xml}.


=item my $twig = $obj->get_twig();

Returns $obj->{twig} if it exists, otherwise derives the twig from
$obj->{xml}.


=item $obj->set_twig(I<$twig>);

Update $obj->{twig} using I<$twig>. This will unset $obj->{xml} so that
the next time get_xml is called it uses $obj->{twig}.


=item my $hashref = $obj->get_dot_hash();

Returns a hashref of the dot formatted attributes extracted from
$obj->{twig}. For example, one hash entry for a SCSI disk would be
$hashref->{'disk.target.bus'} == 'scsi'.


=item my $hashref = $obj->get_hash(I<%maps>);

Returns a hashref of the attributes extracted from $obj->{twig}. Using
the same example above in get_dot_hash, the entry would be
$hashref->{disk}->{target}->{bus} == 'scsi'.

=over 4

=item I<%maps>

get_hash() optionally takes a hash of mappings. See map_keys() for
details.

=back


=item my $hashref = map_keys($hashref, %maps);

Takes a hashref and a hash of mappings to alter the structure of
the hashref. This modifies the hashref in place, and returns it as
a convience.

For example, if you have a hashref that looks like this:

=begin text

{
  'resource' => {
    'name' => 'vm-template',
    'section' => {
      'name' => 'net',
      'option' => {
        'value' => 'dMNjha1UmcWSyo9CkmwfGkYdcx0lJsEYd4KNSl',
        'name' => 'shared-secret'
      }
    },
    'conf-file-line' => '/etc/drbd.d/vm-template.res:3'
  }
}

=end text

And you wish for 'name' to be the key and 'value' to be the value under
option, you would call map_keys() as follows:
  item map_keys($hashref, 'resource.section.option' => 'name=value');

Which would result in the following hash:

=begin text

{
  'resource' => {
    'name' => 'vm-template',
    'section' => {
      'name' => 'net',
      'option' => {
        'shared-secret' => 'dMNjha1UmcWSyo9CkmwfGkYdcx0lJsEYd4KNSl'
      }
    },
    'conf-file-line' => '/etc/drbd.d/vm-template.res:3'
  }
}

=end text

Note that if there are any other hashes under option, they will not be
in the resulting structure. If you want to preserve the other hashes,
then call map_keys() like this:
  map_keys($hashref, 'resource.section.option' => 'name');

=begin text

{
  'resource' => {
    'name' => 'vm-template',
    'section' => {
      'name' => 'net',
      'option' => {
        'shared-secret' => {
          'value' => 'dMNjha1UmcWSyo9CkmwfGkYdcx0lJsEYd4KNSl',
          'name' => 'shared-secret'
        }
      }
    },
    'conf-file-line' => '/etc/drbd.d/vm-template.res:3'
  }
}

=end text

You pass can multiple maps at the same time, but note that this is a
depth-first operation:
  map_keys($hashref, 'resource.section.option' => 'name=value', 'resource.section' => 'name=option');

=begin text

{
  'resource' => {
    'name' => 'vm-template',
    'section' => {
      'net' => {
        'shared-secret' => 'dMNjha1UmcWSyo9CkmwfGkYdcx0lJsEYd4KNSl'
      }
    },
    'conf-file-line' => '/etc/drbd.d/vm-template.res:3'
  }
}

=end text


=item my $bool = $obj->match_dots(I<@dotstring_list>);

Takes an array of dot formatted strings and matches them against
the attributes found in $obj->{twig}. The format of each element of
I<@dotstring_list> is 'disk.target.bus=scsi'. You may also list just
the values (i.e. 'scsi').

If a match is found for every element of I<@dotstring_list>, returns 1,
otherwise returns 0.


=item $obj->set_twig_attr(I<%attrs>);

Set the specified attributes. If an attribute does not exist, it will be
added. The key of the hash is the dotted heirarchy of the device's XML
and the value is what to set that attribute to (e.g. disk.alias.name =>
'virtio-disk0' would set disk.alias.name to virtio-disk0).


=item my $twig = $obj->get_twig_by_path(I<$dotpath>[, I<$twig>]);

Given a dotted path to an element, return that element twig.

For example: disk.address returns the twig for the <address> element.


=item $obj->add_twig_child(I<$dotpath>, I<$twig>);

Add I<$twig> to $obj's twig at I<$dotpath>.


=item my $attr = $obj->get_twig_attr(I<$dotpath>);

Returns the attribute defined at I<$dotpath> of $obj's twig.


=item $obj->del_twig_attr(I<@attrs>);

Delete the specified attributes. Attributes are in the dotted heirarchy
format as seen in set_twig_attr(), but the value is omitted.


=item $obj->delete_xml();

Delete $obj's twig and xml elements.


=item $obj->has_twig();

Returns 1 if $obj has a twig or xml, otherwise returns 0.


=item @hashes = ZHive::Object::XML::hash_dedupe(I<@hashes>);

Takes an array of hasherefs and removes all entries common to all
hashes. For example, if every hashref in I<@hashes> has the entry
'disk.target.bus' => 'scsi', then 'disk.target.bus' will be deleted
from every hash. If only one hash is passed, then it is returned
unaltered. Note that the hashrefs in I<@hashes> are modified directly.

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
