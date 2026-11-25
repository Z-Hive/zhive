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

package ZHive::Device::Disk::SnapshotFunctions;
use parent 'ZHive::Device::Disk';

use strict;
use warnings;

no warnings 'redefine';

use ZHive::Exception;


BEGIN {
	use Exporter ();

	our ($VERSION, @EXPORT, @EXPORT_OK, @ISA);

	$VERSION = 1.00;
	@ISA = ( @ISA, qw(Exporter) );
	@EXPORT = qw(
		activate
	);
	@EXPORT_OK = (@EXPORT);
}

sub activate
{
	my ($self, %opts) = @_;

	if (! $opts{force}) {
		$self->throw("Refusing to activate snapshot without specifying force");
	}

	_call_super($self, 'activate', %opts);
}

sub _call_super
{
	my ($obj, $f, @args) = @_;

	# This class is used for all disk ::Snapshot classes, and while
	# we would normally call using SUPER, since this is not actually in
	# the class hierarchy for any of the ::Snapshot classes, we have
	# to assume the parent class is the same but without ::Snapshot
	# and then call the parent class's function.
	my $r = ref($obj);
	$r =~ s!::Snapshot$!!
		or $obj->throw("Class is not a snapshot: $r");
	$f = "${r}::$f";

	return $obj->$f(@args);
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::SnapshotFunctions - Shared functions for snapshot disk classes


=head1 SYNOPSIS

    use ZHive::Device::Disk::SnapshotFunctions;

    $snapshot->activate(force => 1);


=head2 Parent

L<ZHive::Device::Disk>


=head2 Methods

=over 4

=item $snapshot->activate(I<%opts>);

Activates a snapshot device by calling the parent class activate method.
Requires the force option to be set to prevent accidental activation.

Options:

=over 4

=item B<force> I<1>

Required. Must be set to 1 to activate the snapshot. This is a safety
mechanism to prevent accidental snapshot activation.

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
