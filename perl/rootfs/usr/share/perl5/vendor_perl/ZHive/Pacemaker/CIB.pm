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

package ZHive::Pacemaker::CIB;
use parent 'ZHive::Object';

use strict;
use warnings;

use ZHive::Corosync;
use ZHive::Pacemaker;
use ZHive::Common;
use ZHive::Exception;

use File::Temp qw/tempfile/;

################################################################################
### Class Methods ##############################################################
################################################################################

sub add
{
	my ($self, @action) = @_;

	if (! ZHive::Pacemaker::is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	if (!$self->{_tmpfile}) {
		$self->_init_tmpfile();
	}

	if ($action[0] eq 'pcs') {
		shift(@action);
	}

	if ($action[0] eq 'resource' && $action[1] eq 'cleanup') {
		push(@{ $self->{_to_cleanup} }, $action[2]);
		return 1;
	}

	# 'pcs resource refresh' does not support -f staging; defer to commit()
	# where all pending refreshes are run in parallel.
	if ($action[0] eq 'resource' && $action[1] eq 'refresh') {
		push(@{ $self->{_to_refresh} }, $action[2]);
		return 1;
	}

	my $err;
	popen3([ qw/pcs -f/, $self->{_tmpfile}, @action ], undef, \$err, \$err);
	if (($? >> 8) != 0) {
		$self->throw("Unable to stage action '" . join(' ', @action) . "': $err");
	}

	return 1;
}

sub commit
{
	my $self = shift;

	if (! ZHive::Pacemaker::is_active()) {
		throw("Pacemaker must be active for this function (systemctl start pacemaker)");
	}

	if (!defined($self->{_tmpfile}) || ! -e $self->{_tmpfile}) {
		# No staged CIB changes; still run any deferred refreshes.
		if ($self->{_to_refresh}) {
			$self->_apply_refreshes();
			return 1;
		}
		$self->throw("You must add an action before committing.");
	}

	# Remove lrm_resource history for all queued cleanups directly in the
	# staged CIB file so they are committed in the same cibadmin push below.
	$self->_apply_cleanups();

	# If Pacemaker ever changes its format, you might need to use `pcs cib-push $filename` instead,
	# but currently this is faster:
	my $err;
	popen3([ qw/cibadmin --replace --xml-file/, $self->{_tmpfile} ], undef, \$err, \$err);
	my $ret = ($? >> 8);

	unlink($self->{_tmpfile});
	delete($self->{_tmpfile});

	$self->_unlock() if ZHive::Corosync::get_node_count > 1;

	if ($ret != 0) {
		$self->throw("Failed to commit cib file: $err");
	}

	# Run deferred refreshes after releasing the CIB lock to minimise
	# lock hold time. Refreshes are independent of CIB content.
	$self->_apply_refreshes();

	return 1;
}

sub DESTROY
{
	my $self = shift;

	# Here be dragons: This line must exist!
	# There is some type of destroy race where if we do not attempt to modify the
	# _lock hashref within this DESTROY function, the referenced _lock
	# is destroyed before $self is destroyed, thus preventing us from calling _unlock().
	# This link may shed some light on the issue, though I do not believe it addresses
	# it directly:
	# https://www.perlmonks.org/?node_id=891177
	$self->{_lock} //= undef;

	if (defined($self->{_lock}) && ref($self->{_lock}) eq 'ZHive::Lock::DLM') {
		$self->_unlock();
	}

	return unless (defined($self->{_tmpfile}) && -e $self->{_tmpfile});

	unlink($self->{_tmpfile});
	delete($self->{_tmpfile});
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

sub _unlock
{
	my $self = shift;

	if (! defined($self->{_lock})) {
		$self->throw("_lock is not defined");
	}

	# Every unlock must delete the semaphore or destroy will unlock
	# again. We delete $self->{_lock} before unlocking in case unlock()
	# throws, since DESTROY will try to unlock again otherwise.
	my $lock = delete($self->{_lock});
	$lock->unlock();
}

sub _apply_cleanups
{
	my $self = shift;

	return unless $self->{_to_cleanup};

	require XML::Twig;

	my %to_cleanup = map { $_ => 1 } @{ $self->{_to_cleanup} };

	my $twig = XML::Twig->new();
	$twig->parsefile($self->{_tmpfile});

	for my $lrm_resource ($twig->root()->descendants('lrm_resource')) {
		if ($to_cleanup{ $lrm_resource->att('id') }) {
			$lrm_resource->delete();
		}
	}

	$twig->print_to_file($self->{_tmpfile});
}

sub _apply_refreshes
{
	my $self = shift;

	return unless $self->{_to_refresh};

	# Fork one child per resource so all refreshes run concurrently.
	my @pids;
	for my $resource (@{ $self->{_to_refresh} }) {
		my $pid = fork();
		if (!defined($pid)) {
			# Fall back to serial on fork failure.
			ZHive::Pacemaker->pcs({lock => 0}, 'resource', 'refresh', $resource);
		}
		elsif ($pid == 0) {
			ZHive::Pacemaker->pcs({lock => 0}, 'resource', 'refresh', $resource);
			exit(0);
		}
		else {
			push(@pids, $pid);
		}
	}

	waitpid($_, 0) for @pids;

	delete $self->{_to_refresh};
}

sub _init_tmpfile
{
	my $self = shift;

	if (defined($self->{_tmpfile}) && -e $self->{_tmpfile}) {
		return $self->{_tmpfile};
	}

	if (ZHive::Corosync::get_node_count > 1) {
		$self->{_lock} //= ZHive::Pacemaker::_get_dc_lock();
		$self->{_lock}->lock();
	}

	my ($fh, $filename) = tempfile();
	ZHive::Pacemaker::_get_cib_xml($fh);
	close($fh);

	return $self->{_tmpfile} = $filename;
}

################################################################################
### Overloaded Methods #########################################################
################################################################################

sub pcs
{
	my ($self, @action) = @_;

	return $self->add(@action);
}

sub resource_attr
{
	my $self = shift;
	return ZHive::Pacemaker->resource_attr(@_);
}

sub location_info
{
	my $self = shift;

	my $xml = ZHive::Pacemaker::_parse_xml();
	my $rsc_locations = $xml->{configuration}->{constraints}->{rsc_location};

	return ZHive::Pacemaker::_rsc_location_to_vm_host($rsc_locations);
}

1;
__END__

=head1 NAME

ZHive::Pacemaker::CIB - Stage bulk pcs actions to be committed


=head1 SYNOPSIS

    use ZHive::Pacemaker::CIB;

    $cib = ZHive::Pacemaker::CIB->new();
    $cib->add(qw/resource enable foo/);
    $cib->add(qw/resource enable bar/);
    $cib->commit();


=head2 Parent

L<ZHive::Object>


=head2 Methods

=over 4

=item $cib->add(I<@action>);

Stage @action to be commited


=item $cib->pcs(I<@action>);

Alias for $cib->add(@action) to make call conventions the same between
classful L<ZHive::Pacemaker::CIB> and classless L<ZHive::Pacemaker>


=item $cib->commit();

Commit all actions staged with $cib->add()


=item $hashref = $cib->location_info();

Same as L<ZHive::Pacemaker>->location_info()

Note: Unlike the call of ZHive::Pacemaker->location_info(), this
call gives the location info from the file that was created. That data
may be stale.


=item my $attr = $cib->resource_attr(I<%args>);

Same as L<ZHive::Pacemaker>->resource_attr(I<%args>)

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
